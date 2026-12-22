use rtrb::Consumer;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, Ordering},
};
use std::time::{Duration, Instant};
use wasapi::{DeviceEnumerator, Direction, SampleType, StreamMode, WasapiError, WaveFormat};

type Packet = [u8; 960]; // 10 ms of mono PCM16LE at 48 kHz

pub fn is_virtual_cable(name: &str) -> bool {
    let name = name.trim().to_ascii_lowercase();
    let endpoint = name.split('(').next().unwrap_or_default().trim();
    let endpoint = endpoint.strip_prefix("vb-audio ").unwrap_or(endpoint);
    matches!(
        endpoint,
        "cable input"
            | "cable 16ch input"
            | "cable-a"
            | "cable-b"
            | "cable-c"
            | "cable-d"
            | "cable-a input"
            | "cable-b input"
            | "cable-c input"
            | "cable-d input"
            | "voicemeeter input"
            | "voicemeeter aux input"
            | "voicemeeter vaio3 input"
    ) || endpoint
        .strip_prefix("voicemeeter in ")
        .is_some_and(|n| matches!(n, "1" | "2" | "3" | "4" | "5"))
        || (endpoint.starts_with("line ") && name.contains("(virtual audio cable)"))
}

struct Playout {
    packet: Packet,
    offset: usize,
    playing: bool,
    waiting_since: Option<Instant>,
}

impl Playout {
    fn new() -> Self {
        Self {
            packet: [0; 960],
            offset: 960,
            playing: false,
            waiting_since: None,
        }
    }

    fn fill(&mut self, queue: &mut Consumer<Packet>, output: &mut [u8]) {
        // Use the ring itself as the jitter buffer. Bound catch-up work to one snapshot.
        let queued = queue.slots();
        for _ in 4..queued {
            let _ = queue.pop();
        }
        if !self.playing {
            if queued < 3.min(queue.buffer().capacity()) {
                // Don't carry a short, abandoned burst into the next mic session.
                if queued == 0 {
                    self.waiting_since = None;
                } else if self
                    .waiting_since
                    .get_or_insert_with(Instant::now)
                    .elapsed()
                    >= Duration::from_millis(40)
                {
                    for _ in 0..queued {
                        let _ = queue.pop();
                    }
                    self.waiting_since = None;
                }
                output.fill(0);
                return;
            }
            self.playing = true;
            self.waiting_since = None;
        }

        // A render event need not request a whole number of packets.
        for (i, frame) in output.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            if self.offset == self.packet.len() {
                let Ok(packet) = queue.pop() else {
                    self.playing = false;
                    output[i * 4..].fill(0);
                    return;
                };
                self.packet = packet;
                self.offset = 0;
            }
            let sample = &self.packet[self.offset..self.offset + 2];
            frame[..2].copy_from_slice(sample);
            frame[2..].copy_from_slice(sample);
            self.offset += 2;
        }
    }
}

pub fn run(
    device_id: String,
    mut queue: Consumer<Packet>,
    stop: Arc<AtomicBool>,
    status: Arc<Mutex<String>>,
) {
    if stop.load(Ordering::Acquire) {
        return;
    }
    if let Err(error) = render(&device_id, &mut queue, &stop, &status)
        && !stop.load(Ordering::Acquire)
    {
        *status.lock().unwrap() = format!("虚拟麦克风渲染失败：{error}");
    }
}

fn render(
    device_id: &str,
    queue: &mut Consumer<Packet>,
    stop: &AtomicBool,
    status: &Mutex<String>,
) -> Result<(), Box<dyn std::error::Error>> {
    if device_id.trim().is_empty() {
        return Err("请选择虚拟音频线输入设备".into());
    }
    struct Com;
    impl Drop for Com {
        fn drop(&mut self) {
            // SAFETY: initialized on this thread, before all WASAPI objects.
            unsafe { wasapi::deinitialize() };
        }
    }
    wasapi::initialize_mta().ok()?;
    let _com = Com;

    // Pin the selected endpoint and recheck it here; never use the default speakers.
    let device = DeviceEnumerator::new()?.get_device(device_id)?;
    if device.get_direction() != Direction::Render || !is_virtual_cable(&device.get_friendlyname()?)
    {
        return Err("所选设备不是虚拟音频线输入".into());
    }
    let mut client = device.get_iaudioclient()?;
    let format = WaveFormat::new(16, 16, SampleType::Int, 48_000, 2, None);
    let mode = StreamMode::EventsShared {
        autoconvert: true,
        buffer_duration_hns: client.get_device_period()?.0,
    };
    client.initialize_client(&format, Direction::Render, mode, None)?;
    let event = client.set_get_eventhandle()?;
    let writer = client.get_audiorenderclient()?;
    let mut output = vec![0; client.get_buffer_size()? as usize * 4];
    let mut playout = Playout::new();
    let mut write = || -> Result<bool, WasapiError> {
        let frames = client.get_available_space_in_frames()? as usize;
        if frames > 0 {
            let data = &mut output[..frames * 4];
            playout.fill(queue, data);
            writer.write_to_device(data, None)?;
        }
        Ok(playout.playing)
    };
    let mut receiving = write()?;
    client.start_stream()?;
    let report = |receiving: bool| {
        *status.lock().unwrap() = if receiving {
            "正在接收 iPad 麦克风".into()
        } else {
            "等待 iPad 开启麦克风".into()
        };
    };
    report(receiving);
    while !stop.load(Ordering::Acquire) {
        let playing = match event.wait_for_event(50) {
            // A timeout isn't an audio error. Query padding anyway to detect device loss.
            Ok(()) | Err(WasapiError::EventTimeout) => write()?,
            Err(error) => return Err(error.into()),
        };
        if receiving != playing {
            receiving = playing;
            report(receiving);
        }
    }
    client.stop_stream()?;
    Ok(())
}
