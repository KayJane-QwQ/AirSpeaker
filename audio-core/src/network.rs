use super::{Frame, HEADER, Levels};
use std::collections::HashMap;
use std::net::{SocketAddr, UdpSocket};
use std::sync::{Mutex, atomic::Ordering};
use std::time::{Duration, Instant};

pub type Clients = Mutex<HashMap<SocketAddr, (String, Instant)>>;

#[derive(Default)]
pub struct Microphone {
    pub output: Option<rtrb::Producer<[u8; 960]>>,
    owner: Option<(SocketAddr, Instant)>,
    last_seq: Option<u32>,
}

impl Microphone {
    fn control(&mut self, socket: &UdpSocket, addr: SocketAddr, bytes: &[u8]) {
        if self
            .owner
            .is_some_and(|(_, t)| t.elapsed() > Duration::from_secs(5))
        {
            self.owner = None;
        }
        let mine = self.owner.is_some_and(|(peer, _)| peer == addr);
        if bytes == b"MIC?" {
            let available = self.output.as_ref().is_some_and(|q| !q.is_abandoned());
            if available && (mine || self.owner.is_none()) {
                if !mine {
                    self.last_seq = None;
                }
                self.owner = Some((addr, Instant::now()));
                let _ = socket.send_to(b"MIC+", addr);
            } else {
                let _ = socket.send_to(b"MIC-", addr);
            }
        } else if mine && bytes == b"MIC!" {
            self.owner = None;
        } else if mine && bytes.len() == 968 && bytes.starts_with(b"MIC1") {
            let seq = u32::from_le_bytes(bytes[4..8].try_into().unwrap());
            if self
                .last_seq
                .is_some_and(|prev| (seq.wrapping_sub(prev) as i32) <= 0)
            {
                return;
            }
            self.last_seq = Some(seq);
            if let Some(output) = &mut self.output {
                let _ = output.push(bytes[8..].try_into().unwrap());
            }
        }
    }
}

pub struct Stream {
    pub socket: UdpSocket,
    pub queue: rtrb::Consumer<Frame>,
}

impl Stream {
    pub fn pump(
        &mut self,
        clients: &Clients,
        levels: &Levels,
        mic: &Mutex<Microphone>,
        mut web: impl FnMut(&[u8]),
    ) {
        let mut buf = [0; 1024];
        // Bound control work so audio always gets a turn.
        for _ in 0..32 {
            let Ok((n, addr)) = self.socket.recv_from(&mut buf) else {
                break;
            };
            if buf[..n].starts_with(b"MIC") {
                if clients.lock().unwrap().contains_key(&addr) {
                    mic.lock().unwrap().control(&self.socket, addr, &buf[..n]);
                }
                continue;
            }
            let Ok(msg) = std::str::from_utf8(&buf[..n]) else {
                continue;
            };
            let msg = msg.trim();
            if msg == "BYE" {
                clients.lock().unwrap().remove(&addr);
                mic.lock().unwrap().control(&self.socket, addr, b"MIC!");
            } else if msg == "HELLO" || msg.starts_with("HELLO|") {
                let name = msg.strip_prefix("HELLO|").unwrap_or("").trim();
                let name = if name.is_empty() { "iPad" } else { name };
                clients
                    .lock()
                    .unwrap()
                    .insert(addr, (name.into(), Instant::now()));
                let _ = self.socket.send_to(b"ACK", addr);
            }
        }
        clients
            .lock()
            .unwrap()
            .retain(|_, (_, seen)| seen.elapsed() < Duration::from_secs(30));
        while let Ok(frame) = self.queue.pop() {
            if frame.generation != levels.generation.load(Ordering::Acquire)
                || frame.created.elapsed() > Duration::from_millis(40)
            {
                continue;
            }
            for addr in clients.lock().unwrap().keys() {
                let _ = self.socket.send_to(&frame.bytes, addr);
            }
            web(&frame.bytes[HEADER..]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Packetizer;

    #[test]
    fn loopback_handshake_audio_and_disconnect() {
        let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
        socket
            .set_read_timeout(Some(Duration::from_millis(5)))
            .unwrap();
        let receiver = UdpSocket::bind("127.0.0.1:0").unwrap();
        receiver.connect(socket.local_addr().unwrap()).unwrap();
        receiver
            .set_read_timeout(Some(Duration::from_secs(1)))
            .unwrap();
        let (mut tx, queue) = rtrb::RingBuffer::new(8);
        let mut stream = Stream { socket, queue };
        let clients = Clients::default();
        let levels = Levels::default();
        let mic = Mutex::new(Microphone::default());
        receiver.send(b"HELLO|iPad").unwrap();
        let mut payload = vec![];
        Packetizer::new().push(&[0; 1920], &levels, 0, |f| assert!(tx.push(f).is_ok()));
        stream.pump(&clients, &levels, &mic, |pcm| {
            payload.extend_from_slice(pcm)
        });
        let mut data = [0; 1024];
        assert_eq!(receiver.recv(&mut data).unwrap(), 3);
        assert_eq!(&data[..3], b"ACK");
        assert_eq!(receiver.recv(&mut data).unwrap(), 976);
        assert_eq!(&data[..4], b"WAA1");
        assert_eq!(payload, data[16..976]);
        receiver.send(b"MIC?").unwrap();
        stream.pump(&clients, &levels, &mic, |_| unreachable!());
        assert_eq!(receiver.recv(&mut data).unwrap(), 4);
        assert_eq!(&data[..4], b"MIC-");
        let (tx, mut rx) = rtrb::RingBuffer::new(4);
        mic.lock().unwrap().output = Some(tx);
        receiver.send(b"MIC?").unwrap();
        stream.pump(&clients, &levels, &mic, |_| unreachable!());
        assert_eq!(receiver.recv(&mut data).unwrap(), 4);
        assert_eq!(&data[..4], b"MIC+");
        let mut packet = [42; 968];
        packet[..4].copy_from_slice(b"MIC1");
        receiver.send(&packet).unwrap();
        receiver.send(&packet).unwrap();
        receiver.send(b"MIC!").unwrap();
        packet[4] += 1;
        receiver.send(&packet).unwrap();
        receiver.send(b"BYE").unwrap();
        stream.pump(&clients, &levels, &mic, |_| unreachable!());
        assert_eq!(rx.pop().unwrap(), [42; 960]);
        assert!(rx.pop().is_err());
        assert!(clients.lock().unwrap().is_empty());
    }
}
