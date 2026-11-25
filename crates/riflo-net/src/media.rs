use bytes::{Bytes, BytesMut};
use riflo_core::{CompletedFrame, EncodedFrameRef, Fragmenter, Reassembler, ReassemblerConfig};
use riflo_protocol::{Codec, parse_video_fragment};

use crate::{Result, RifloConnection};

pub struct MediaSender {
    fragmenter: Fragmenter,
    frame_seq: u32,
    wire: BytesMut,
}

impl MediaSender {
    pub fn new(fragment_payload: usize) -> riflo_core::Result<Self> {
        Ok(Self {
            fragmenter: Fragmenter::new(fragment_payload)?,
            frame_seq: 0,
            wire: BytesMut::new(),
        })
    }

    pub fn stride(&self) -> usize {
        self.fragmenter.stride()
    }

    pub fn send_frame(
        &mut self,
        connection: &RifloConnection,
        payload: &[u8],
        capture_ts_ns: u64,
        codec: Codec,
        stream_id: u8,
        keyframe: bool,
    ) -> Result<u16> {
        self.frame_seq = self.frame_seq.wrapping_add(1);
        let frame = EncodedFrameRef {
            frame_seq: self.frame_seq,
            capture_ts_ns,
            codec,
            stream_id,
            keyframe,
            payload,
        };
        let count = self.fragmenter.fragment_count_for(payload.len())?;
        for index in 0..count {
            self.fragmenter
                .write_fragment(frame, index, &mut self.wire)?;
            let datagram = self.wire.split().freeze();
            connection.send_datagram(datagram)?;
        }
        Ok(count)
    }

    pub const fn frame_seq(&self) -> u32 {
        self.frame_seq
    }
}

pub struct MediaReceiver {
    reassembler: Reassembler,
}

impl MediaReceiver {
    pub fn new(config: ReassemblerConfig) -> Self {
        Self {
            reassembler: Reassembler::new(config),
        }
    }

    pub fn process_datagram(
        &mut self,
        datagram: &Bytes,
        now_ns: u64,
    ) -> riflo_core::Result<Option<usize>> {
        use riflo_core::InsertOutcome;
        let fragment = parse_video_fragment(datagram)?;
        match self.reassembler.insert(fragment, now_ns)? {
            InsertOutcome::Complete { slot } => Ok(Some(slot)),
            InsertOutcome::Incomplete | InsertOutcome::Duplicate | InsertOutcome::TooLate => {
                Ok(None)
            }
        }
    }

    pub fn completed_frame(&self, slot: usize) -> riflo_core::Result<CompletedFrame> {
        self.reassembler.completed_frame(slot)
    }

    pub fn frame_bytes(&self, slot: usize) -> riflo_core::Result<&[u8]> {
        self.reassembler.frame_bytes(slot)
    }

    pub fn release_slot(&mut self, slot: usize) -> riflo_core::Result<()> {
        self.reassembler.release_slot(slot)
    }

    pub fn scan_expired(&mut self, now_ns: u64) -> Vec<u32> {
        self.reassembler.expired_frames(now_ns)
    }
}
