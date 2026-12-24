//! Hears what another program plays (Spotify Soloist), so the background can follow
//! its beat as it follows our own engine's. Nothing is kept or changed.

use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

use wasapi::{AudioClient, Direction, SampleType, StreamMode, WaveFormat};

use crate::eq::BeatDetector;

const RATE: u32 = 48_000;
/// Below this it is silence: not fed, so it does not cover the level of our own engine.
const SILENCE: f32 = 1e-4;

/// Bumped by each call: the listener of an older one stops.
static CURRENT: AtomicU32 = AtomicU32::new(0);

/// Follows the beat of the process `pid` (needs Windows 10 2004); 0 stops listening.
pub fn listen_to_process(pid: u32) {
    let run = CURRENT.fetch_add(1, Relaxed) + 1;
    if pid == 0 {
        return;
    }
    std::thread::spawn(move || {
        if let Err(e) = listen(pid, run) {
            eprintln!("beat of process {pid}: {e}");
        }
    });
}

fn listen(pid: u32, run: u32) -> Result<(), Box<dyn std::error::Error>> {
    wasapi::initialize_mta().ok()?;
    let format = WaveFormat::new(32, 32, SampleType::Float, RATE as usize, 2, None);
    let mut client = AudioClient::new_application_loopback_client(pid, true)?;
    let mode = StreamMode::EventsShared { autoconvert: true, buffer_duration_hns: 0 };
    client.initialize_client(&format, Direction::Capture, mode, None)?;
    let event = client.set_get_eventhandle()?;
    let capture = client.get_audiocaptureclient()?;
    client.start_stream()?;

    let mut beat = LevelledBeat::new();
    let mut bytes = std::collections::VecDeque::new();
    while CURRENT.load(Relaxed) == run {
        // Times out while the process is silent.
        let _ = event.wait_for_event(500);
        while capture.get_next_packet_size()?.unwrap_or(0) > 0 {
            capture.read_from_device_to_deque(&mut bytes)?;
        }
        for frame in bytes.make_contiguous().chunks_exact(8) {
            beat.feed(f32::from_le_bytes([frame[0], frame[1], frame[2], frame[3]]));
        }
        bytes.clear();
    }
    client.stop_stream()?;
    Ok(())
}

/// The sound comes with the program's volume applied: evens it out for the detector.
struct LevelledBeat {
    detector: BeatDetector,
    peak: f32,
}

impl LevelledBeat {
    fn new() -> Self {
        Self { detector: BeatDetector::new(RATE), peak: 0.0 }
    }

    fn feed(&mut self, x: f32) {
        // Halves in about five seconds, so a lowered volume is soon followed.
        self.peak = (self.peak * 0.999_997).max(x.abs());
        if self.peak > SILENCE {
            self.detector.feed(x / self.peak);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_quiet_song_still_has_its_beats() {
        let mut beat = LevelledBeat::new();
        for i in 0..RATE * 8 {
            let t = i as f32 / RATE as f32;
            // A 60 Hz kick twice a second, at a volume of about 0.3%.
            let kick = (-(t % 0.5) * 18.0).exp() * (t * 60.0 * std::f32::consts::TAU).sin();
            beat.feed(kick * 0.003);
        }
        assert!((14..=17).contains(&beat.detector.hits), "{}", beat.detector.hits);
    }

    #[test]
    fn silence_is_ignored() {
        let mut beat = LevelledBeat::new();
        (0..RATE).for_each(|_| beat.feed(0.0));
        assert_eq!(beat.detector.hits, 0);
    }

    /// `BEAT_PID=<pid of something playing> cargo test hears_a_process -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn hears_a_process() {
        let pid = std::env::var("BEAT_PID").unwrap().parse().unwrap();
        let before = crate::BEATS.load(Relaxed);
        listen_to_process(pid);
        std::thread::sleep(std::time::Duration::from_secs(6));
        listen_to_process(0);
        let beats = crate::BEATS.load(Relaxed) - before;
        println!("{beats} beats in 6 s");
        assert!(beats > 5);
    }
}
