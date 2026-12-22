use crate::{
    Frame, Levels, Packetizer, mic,
    network::{Clients, Microphone, Stream},
};
use std::{
    ffi::{CStr, CString, c_char},
    net::UdpSocket,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle, Thread},
    time::{Duration, Instant},
};
use wasapi::{DeviceEnumerator, Direction, SampleType, StreamMode, WaveFormat};

// WPF is single-instance. Native threads are joined before releasing the web callback.
static ENGINE: Mutex<Option<Engine>> = Mutex::new(None);
type Pair = extern "C" fn(*const c_char, *const c_char);
type Web = extern "C" fn(*const u8, i32);

#[derive(Default)]
struct State {
    shutdown: AtomicBool,
    levels: Levels,
    device: Mutex<Option<String>>,
    status: Mutex<String>,
    clients: Clients,
    microphone: Mutex<Microphone>,
    mic_endpoint: Mutex<Option<String>>,
    mic_status: Arc<Mutex<String>>,
}

struct Engine {
    state: Arc<State>,
    network: JoinHandle<()>,
    capture: JoinHandle<()>,
    renderer: Option<(Arc<AtomicBool>, JoinHandle<()>)>,
}

impl Engine {
    fn stop_mic(&mut self) {
        *self.state.microphone.lock().unwrap() = Microphone::default();
        if let Some((stop, worker)) = self.renderer.take() {
            stop.store(true, Ordering::Release);
            let _ = worker.join();
            *self.state.mic_endpoint.lock().unwrap() = None;
            self.state.levels.generation.fetch_add(1, Ordering::Release);
            self.capture.thread().unpark();
        }
        *self.state.mic_status.lock().unwrap() = "已关闭".into();
    }
}

#[unsafe(no_mangle)]
extern "C" fn air_open(port: u16, web: Web) -> i32 {
    let mut engine = ENGINE.lock().unwrap();
    if engine.is_some() {
        return 0;
    }
    let Ok(socket) = UdpSocket::bind(("0.0.0.0", port)) else {
        return 0;
    };
    if socket.set_nonblocking(true).is_err() {
        return 0;
    }
    let state = Arc::new(State::default());
    let (tx, queue) = rtrb::RingBuffer::new(8);
    let mut stream = Stream { socket, queue };
    let net = state.clone();
    let network = thread::spawn(move || {
        while !net.shutdown.load(Ordering::Acquire) {
            stream.pump(&net.clients, &net.levels, &net.microphone, |pcm| {
                web(pcm.as_ptr(), pcm.len() as i32)
            });
            let ms = if net.microphone.lock().unwrap().output.is_some() {
                4
            } else {
                30
            };
            thread::park_timeout(Duration::from_millis(ms));
        }
    });
    let wake = network.thread().clone();
    let source = state.clone();
    let capture = thread::spawn(move || capture_loop(source, tx, wake));
    *engine = Some(Engine {
        state,
        network,
        capture,
        renderer: None,
    });
    1
}

fn capture_loop(state: Arc<State>, mut tx: rtrb::Producer<Frame>, wake: Thread) {
    if wasapi::initialize_mta().is_err() {
        *state.status.lock().unwrap() = "音频系统初始化失败".into();
        return;
    }
    let mut packet = Packetizer::new();
    while !state.shutdown.load(Ordering::Acquire) {
        let generation = state.levels.generation.load(Ordering::Acquire);
        let device = state.device.lock().unwrap().clone();
        if let Some(id) = device {
            packet.offset = crate::HEADER;
            if let Err(err) = session(&id, &state, generation, &mut packet, &mut tx, &wake) {
                *state.status.lock().unwrap() = format!("采集失败，正在重试：{err}");
                thread::park_timeout(Duration::from_secs(1));
            }
        } else {
            thread::park();
        }
    }
    // SAFETY: paired with this thread's successful initialize_mta, after all COM objects dropped.
    unsafe { wasapi::deinitialize() };
}

fn session(
    id: &str,
    state: &State,
    generation: u64,
    packet: &mut Packetizer,
    tx: &mut rtrb::Producer<Frame>,
    wake: &Thread,
) -> Result<(), wasapi::WasapiError> {
    let devices = DeviceEnumerator::new()?;
    let device = if id.is_empty() {
        devices.get_default_device(Direction::Render)?
    } else {
        devices.get_device(id)?
    };
    let current = device.get_id()?;
    // Never broadcast a virtual microphone back to other listeners, including
    // when installing a virtual cable changed Windows' default output.
    if device.get_direction() != Direction::Render
        || state.mic_endpoint.lock().unwrap().as_ref() == Some(&current)
    {
        *state.status.lock().unwrap() = "请选择独立于麦克风的播放设备".into();
        thread::park_timeout(Duration::from_secs(1));
        return Ok(());
    }
    let mut client = device.get_iaudioclient()?;
    let format = WaveFormat::new(32, 32, SampleType::Float, 48000, 2, None);
    let mode = StreamMode::EventsShared {
        autoconvert: true,
        buffer_duration_hns: 200_000,
    };
    client.initialize_client(&format, Direction::Capture, mode, None)?;
    let event = client.set_get_eventhandle()?;
    let mut buf = vec![0; client.get_buffer_size()? as usize * 8];
    let source = client.get_audiocaptureclient()?;
    client.start_stream()?;
    *state.status.lock().unwrap() =
        format!("48 kHz · {}", device.get_friendlyname().unwrap_or_default());
    let mut checked = Instant::now();
    while state.levels.generation.load(Ordering::Acquire) == generation
        && !state.shutdown.load(Ordering::Acquire)
    {
        if event.wait_for_event(50).is_err() {
            state.levels.decay();
        }
        while source.get_next_packet_size()?.unwrap_or(0) > 0 {
            let (frames, _) = source.read_from_device(&mut buf)?;
            if frames == 0 {
                break;
            }
            packet.push(
                &buf[..frames as usize * 8],
                &state.levels,
                generation,
                |frame| {
                    if tx.push(frame).is_ok() {
                        wake.unpark();
                    }
                },
            );
        }
        if id.is_empty() && checked.elapsed() >= Duration::from_secs(1) {
            if devices.get_default_device(Direction::Render)?.get_id()? != current {
                break;
            }
            checked = Instant::now();
        }
    }
    client.stop_stream()
}

#[unsafe(no_mangle)]
extern "C" fn air_close() {
    if let Some(mut engine) = ENGINE.lock().unwrap().take() {
        engine.state.shutdown.store(true, Ordering::Release);
        engine.capture.thread().unpark();
        engine.network.thread().unpark();
        engine.stop_mic();
        let _ = engine.capture.join();
        let _ = engine.network.join();
    }
}

// SAFETY: P/Invoke supplies NUL-terminated UTF-8 for the duration of each call.
#[unsafe(no_mangle)]
unsafe extern "C" fn air_select(id: *const c_char, microphone: i32) {
    let mut lock = ENGINE.lock().unwrap();
    let Some(e) = lock.as_mut() else { return };
    let selected =
        (!id.is_null()).then(|| unsafe { CStr::from_ptr(id) }.to_string_lossy().into_owned());
    if microphone == 0 {
        *e.state.device.lock().unwrap() = selected;
        e.state.levels.generation.fetch_add(1, Ordering::Release);
        e.capture.thread().unpark();
    } else {
        e.stop_mic();
        if let Some(id) = selected.filter(|s| !s.is_empty()) {
            *e.state.mic_endpoint.lock().unwrap() = Some(id.clone());
            e.state.levels.generation.fetch_add(1, Ordering::Release);
            e.capture.thread().unpark();
            let (tx, rx) = rtrb::RingBuffer::new(8);
            let status = e.state.mic_status.clone();
            *status.lock().unwrap() = "正在连接虚拟音频线".into();
            let stop = Arc::new(AtomicBool::new(false));
            let signal = stop.clone();
            let worker = thread::spawn(move || mic::run(id, rx, signal, status));
            e.renderer = Some((stop, worker));
            e.state.microphone.lock().unwrap().output = Some(tx);
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn air_gain(value: f32) {
    if let Some(e) = ENGINE.lock().unwrap().as_ref() {
        e.state
            .levels
            .gain
            .store(value.clamp(0., 1.5).to_bits(), Ordering::Relaxed);
    }
}

#[unsafe(no_mangle)]
extern "C" fn air_peak(channel: usize) -> f32 {
    ENGINE.lock().unwrap().as_ref().map_or(0., |e| {
        f32::from_bits(e.state.levels.peaks[channel & 1].load(Ordering::Relaxed))
    })
}

fn report(callback: Pair, a: &str, b: &str) {
    if let (Ok(a), Ok(b)) = (CString::new(a), CString::new(b)) {
        callback(a.as_ptr(), b.as_ptr());
    }
}

// Called synchronously on WPF's COM-initialized STA. Strings are borrowed only during callbacks.
#[unsafe(no_mangle)]
extern "C" fn air_devices(virtual_only: i32, callback: Pair) {
    let Ok(devices) =
        DeviceEnumerator::new().and_then(|d| d.get_device_collection(Direction::Render))
    else {
        return;
    };
    for dev in devices.into_iter().flatten() {
        if let (Ok(id), Ok(name)) = (dev.get_id(), dev.get_friendlyname())
            && (virtual_only == 0 || mic::is_virtual_cable(&name))
        {
            report(callback, &id, &name);
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn air_snapshot(clients: i32, callback: Pair) {
    if let Some(e) = ENGINE.lock().unwrap().as_ref() {
        if clients != 0 {
            for (addr, (name, _)) in e.state.clients.lock().unwrap().iter() {
                report(callback, name, &addr.ip().to_string());
            }
        } else {
            report(
                callback,
                &e.state.status.lock().unwrap(),
                &e.state.mic_status.lock().unwrap(),
            );
        }
    }
}
