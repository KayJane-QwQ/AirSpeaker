//! One engine per WinAirAudio process. Only the network thread calls into .NET.
#![cfg(any(windows, test))]

#[cfg(windows)]
mod mic;
mod network;
#[cfg(windows)]
mod windows;

use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::time::Instant;

const HEADER: usize = 16;
const SIZE: usize = HEADER + 240 * 4;

struct Frame {
    bytes: [u8; SIZE],
    created: Instant,
    generation: u64,
}

#[derive(Default)]
struct Levels {
    gain: AtomicU32,
    peaks: [AtomicU32; 2],
    generation: AtomicU64,
}

impl Levels {
    fn decay(&self) {
        for peak in &self.peaks {
            let value = f32::from_bits(peak.load(Ordering::Relaxed));
            peak.store((value * 0.5).to_bits(), Ordering::Relaxed);
        }
    }
}

struct Packetizer {
    bytes: [u8; SIZE],
    offset: usize,
    seq: u32,
    start: Instant,
}

impl Packetizer {
    fn new() -> Self {
        let mut bytes = [0; SIZE];
        bytes[..4].copy_from_slice(b"WAA1");
        Self {
            bytes,
            offset: HEADER,
            seq: 0,
            start: Instant::now(),
        }
    }

    // WASAPI's shared-mode converter supplies interleaved stereo Float32 @ 48 kHz.
    fn push(
        &mut self,
        samples: &[u8],
        levels: &Levels,
        generation: u64,
        mut emit: impl FnMut(Frame),
    ) {
        let gain = f32::from_bits(levels.gain.load(Ordering::Relaxed));
        let mut peaks = [0f32; 2];
        for (i, sample) in samples.as_chunks::<4>().0.iter().enumerate() {
            let value = (f32::from_le_bytes(*sample) * gain).clamp(-1., 1.);
            peaks[i % 2] = peaks[i % 2].max(value.abs());
            let pcm = (value * 32767.) as i16;
            self.bytes[self.offset..self.offset + 2].copy_from_slice(&pcm.to_le_bytes());
            self.offset += 2;
            if self.offset == SIZE {
                self.seq = self.seq.wrapping_add(1);
                let created = Instant::now();
                let micros = created.duration_since(self.start).as_micros() as u64;
                self.bytes[4..8].copy_from_slice(&self.seq.to_le_bytes());
                self.bytes[8..16].copy_from_slice(&micros.to_le_bytes());
                emit(Frame {
                    bytes: self.bytes,
                    created,
                    generation,
                });
                self.offset = HEADER;
            }
        }
        for (peak, value) in levels.peaks.iter().zip(peaks) {
            let prev = f32::from_bits(peak.load(Ordering::Relaxed));
            peak.store(value.max(prev * 0.78).to_bits(), Ordering::Relaxed);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn split_buffers_stereo_clipping_and_sequence_wrap() {
        let mut p = Packetizer::new();
        p.seq = u32::MAX - 1;
        let levels = Levels::default();
        levels.gain.store(1.5f32.to_bits(), Ordering::Relaxed);
        let samples = [1f32, -0.5].map(f32::to_le_bytes).concat().repeat(480);
        let mut frames = vec![];
        for chunk in samples.chunks(8 * 73) {
            p.push(chunk, &levels, 1, |f| frames.push(f.bytes));
        }
        assert_eq!(frames.len(), 2);
        assert_eq!(frames[0].len(), 976);
        assert_eq!(&frames[0][..8], b"WAA1\xff\xff\xff\xff");
        assert_eq!(&frames[1][4..8], &[0; 4]);
        for pair in frames[0][HEADER..].as_chunks::<4>().0 {
            assert_eq!(pair, &[0xff, 0x7f, 0x01, 0xa0]);
        }
        levels.decay();
        assert_eq!(f32::from_bits(levels.peaks[0].load(Ordering::Relaxed)), 0.5);
    }

    #[test]
    fn mute_preserves_packet_cadence() {
        let mut count = 0;
        Packetizer::new().push(
            &1f32.to_le_bytes().repeat(960),
            &Levels::default(),
            0,
            |f| {
                assert_eq!(&f.bytes[HEADER..], &[0; 960]);
                count += 1;
            },
        );
        assert_eq!(count, 2);
    }
}
