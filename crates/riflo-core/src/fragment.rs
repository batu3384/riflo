use bytes::BytesMut;
use riflo_protocol::{
    Codec, MAX_DATAGRAM_LEN, VIDEO_FRAGMENT_HEADER_LEN, VideoFragmentRef, encode_video_fragment,
    fragment_count,
};

use crate::{CoreError, Result};

pub const FRAME_POOL_SLOT_COUNT: usize = 4;
pub const DEFAULT_MAX_FRAME_BYTES: usize = 2 * 1024 * 1024;
pub const DEFAULT_FRAGMENT_STRIDE: usize = riflo_protocol::DEFAULT_VIDEO_FRAGMENT_PAYLOAD;
pub const MAX_FRAME_AGE_NS: u64 = 150_000_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EncodedFrameRef<'a> {
    pub frame_seq: u32,
    pub capture_ts_ns: u64,
    pub codec: Codec,
    pub stream_id: u8,
    pub keyframe: bool,
    pub payload: &'a [u8],
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Fragmenter {
    max_fragment_payload: usize,
}

impl Fragmenter {
    pub fn new(max_fragment_payload: usize) -> Result<Self> {
        if max_fragment_payload == 0
            || max_fragment_payload + VIDEO_FRAGMENT_HEADER_LEN > MAX_DATAGRAM_LEN
        {
            return Err(CoreError::InvalidFragmentCapacity);
        }
        Ok(Self {
            max_fragment_payload,
        })
    }

    pub const fn stride(&self) -> usize {
        self.max_fragment_payload
    }

    pub fn fragment_count_for(&self, frame_len: usize) -> Result<u16> {
        fragment_count(frame_len, self.max_fragment_payload).map_err(CoreError::from)
    }

    pub fn write_fragment(
        &self,
        frame: EncodedFrameRef<'_>,
        fragment_index: u16,
        out: &mut BytesMut,
    ) -> Result<u16> {
        if frame.payload.is_empty() {
            return Err(CoreError::EmptyFrame);
        }
        let count = self.fragment_count_for(frame.payload.len())?;
        if fragment_index >= count {
            return Err(CoreError::FragmentMetadataMismatch);
        }
        let start = usize::from(fragment_index) * self.max_fragment_payload;
        let end = (start + self.max_fragment_payload).min(frame.payload.len());
        let fragment = VideoFragmentRef {
            frame_seq: frame.frame_seq,
            fragment_index,
            fragment_count: count,
            capture_ts_ns: frame.capture_ts_ns,
            codec: frame.codec,
            stream_id: frame.stream_id,
            keyframe: frame.keyframe,
            last_fragment: fragment_index + 1 == count,
            payload: &frame.payload[start..end],
        };
        encode_video_fragment(fragment, out)?;
        Ok(count)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ReassemblerConfig {
    pub slot_count: usize,
    pub slot_capacity: usize,
    pub fragment_stride: usize,
    pub max_frame_age_ns: u64,
}

impl Default for ReassemblerConfig {
    fn default() -> Self {
        Self {
            slot_count: FRAME_POOL_SLOT_COUNT,
            slot_capacity: DEFAULT_MAX_FRAME_BYTES,
            fragment_stride: DEFAULT_FRAGMENT_STRIDE,
            max_frame_age_ns: MAX_FRAME_AGE_NS,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InsertOutcome {
    Incomplete,
    Complete { slot: usize },
    Duplicate,
    TooLate,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CompletedFrame {
    pub frame_seq: u32,
    pub capture_ts_ns: u64,
    pub codec: Codec,
    pub stream_id: u8,
    pub keyframe: bool,
    pub len: usize,
}

struct Slot {
    active: bool,
    frame_seq: u32,
    capture_ts_ns: u64,
    codec: Codec,
    stream_id: u8,
    keyframe: bool,
    fragment_count: u16,
    received_count: u16,
    received: Vec<u64>,
    total_len: usize,
    first_seen_ns: u64,
    data: Vec<u8>,
}

impl Slot {
    fn new(capacity: usize) -> Self {
        Self {
            active: false,
            frame_seq: 0,
            capture_ts_ns: 0,
            codec: Codec::Hevc,
            stream_id: 0,
            keyframe: false,
            fragment_count: 0,
            received_count: 0,
            received: Vec::new(),
            total_len: 0,
            first_seen_ns: 0,
            data: vec![0; capacity],
        }
    }

    fn reset(&mut self, fragment: &VideoFragmentRef<'_>, now_ns: u64) {
        self.active = true;
        self.frame_seq = fragment.frame_seq;
        self.capture_ts_ns = fragment.capture_ts_ns;
        self.codec = fragment.codec;
        self.stream_id = fragment.stream_id;
        self.keyframe = fragment.keyframe;
        self.fragment_count = fragment.fragment_count;
        self.received_count = 0;
        self.total_len = 0;
        self.first_seen_ns = now_ns;
        self.received.clear();
        self.received
            .resize(usize::from(fragment.fragment_count).div_ceil(64), 0);
    }

    fn mark_received(&mut self, index: u16) -> bool {
        let word = usize::from(index / 64);
        let mask = 1_u64 << (index % 64);
        if word >= self.received.len() || self.received[word] & mask != 0 {
            return false;
        }
        self.received[word] |= mask;
        self.received_count += 1;
        true
    }
}

pub struct Reassembler {
    config: ReassemblerConfig,
    slots: Vec<Slot>,
    newest_frame_seq: Option<u32>,
}

impl Reassembler {
    pub fn new(config: ReassemblerConfig) -> Self {
        Self {
            config,
            slots: (0..config.slot_count)
                .map(|_| Slot::new(config.slot_capacity))
                .collect(),
            newest_frame_seq: None,
        }
    }

    pub fn insert(&mut self, fragment: VideoFragmentRef<'_>, now_ns: u64) -> Result<InsertOutcome> {
        if fragment.payload.is_empty() {
            return Err(CoreError::EmptyFrame);
        }
        self.validate_stride(&fragment)?;
        if let Some(newest) = self.newest_frame_seq {
            let is_older =
                fragment.frame_seq != newest && newest.wrapping_sub(fragment.frame_seq) < (1 << 31);
            if is_older && self.find_slot(fragment.frame_seq).is_none() {
                return Ok(InsertOutcome::TooLate);
            }
        }

        let slot_index = match self.find_slot(fragment.frame_seq) {
            Some(index) => {
                let slot = &self.slots[index];
                if slot.fragment_count != fragment.fragment_count
                    || slot.codec != fragment.codec
                    || slot.stream_id != fragment.stream_id
                {
                    return Err(CoreError::FragmentMetadataMismatch);
                }
                index
            }
            None => self.allocate_slot(&fragment, now_ns)?,
        };

        let stride = self.config.fragment_stride;
        let capacity = self.config.slot_capacity;
        let start = usize::from(fragment.fragment_index) * stride;
        let end = start + fragment.payload.len();
        if end > capacity {
            return Err(CoreError::FrameTooLarge { len: end, capacity });
        }
        let slot = &mut self.slots[slot_index];
        if !slot.mark_received(fragment.fragment_index) {
            return Ok(InsertOutcome::Duplicate);
        }
        slot.data[start..end].copy_from_slice(fragment.payload);
        slot.total_len = slot.total_len.max(end);
        if slot.received_count == slot.fragment_count {
            Ok(InsertOutcome::Complete { slot: slot_index })
        } else {
            Ok(InsertOutcome::Incomplete)
        }
    }

    pub fn completed_frame(&self, slot_index: usize) -> Result<CompletedFrame> {
        let slot = self
            .slots
            .get(slot_index)
            .ok_or(CoreError::UnknownSlot(slot_index))?;
        if !slot.active || slot.received_count != slot.fragment_count {
            return Err(CoreError::UnknownSlot(slot_index));
        }
        Ok(CompletedFrame {
            frame_seq: slot.frame_seq,
            capture_ts_ns: slot.capture_ts_ns,
            codec: slot.codec,
            stream_id: slot.stream_id,
            keyframe: slot.keyframe,
            len: slot.total_len,
        })
    }

    pub fn frame_bytes(&self, slot_index: usize) -> Result<&[u8]> {
        let frame = self.completed_frame(slot_index)?;
        Ok(&self.slots[slot_index].data[..frame.len])
    }

    pub fn release_slot(&mut self, slot_index: usize) -> Result<()> {
        let slot = self
            .slots
            .get_mut(slot_index)
            .ok_or(CoreError::UnknownSlot(slot_index))?;
        slot.active = false;
        Ok(())
    }

    pub fn expired_frames(&mut self, now_ns: u64) -> Vec<u32> {
        let mut expired = Vec::new();
        for slot in &mut self.slots {
            if slot.active
                && slot.received_count != slot.fragment_count
                && now_ns.saturating_sub(slot.first_seen_ns) > self.config.max_frame_age_ns
            {
                expired.push(slot.frame_seq);
                slot.active = false;
            }
        }
        expired
    }

    pub fn active_incomplete_count(&self) -> usize {
        self.slots
            .iter()
            .filter(|slot| slot.active && slot.received_count != slot.fragment_count)
            .count()
    }

    fn validate_stride(&self, fragment: &VideoFragmentRef<'_>) -> Result<()> {
        let stride = self.config.fragment_stride;
        if stride == 0 {
            return Err(CoreError::InvalidFragmentCapacity);
        }
        if fragment.last_fragment {
            if fragment.payload.len() > stride && fragment.fragment_count > 1 {
                return Err(CoreError::FragmentMetadataMismatch);
            }
        } else if fragment.payload.len() != stride {
            return Err(CoreError::FragmentMetadataMismatch);
        }
        Ok(())
    }

    fn find_slot(&self, frame_seq: u32) -> Option<usize> {
        self.slots
            .iter()
            .position(|slot| slot.active && slot.frame_seq == frame_seq)
    }

    fn allocate_slot(&mut self, fragment: &VideoFragmentRef<'_>, now_ns: u64) -> Result<usize> {
        let index = self
            .slots
            .iter()
            .position(|slot| !slot.active)
            .ok_or(CoreError::SlotOccupied)?;
        self.slots[index].reset(fragment, now_ns);
        self.newest_frame_seq = Some(self.newest_frame_seq.map_or(fragment.frame_seq, |current| {
            current.max(fragment.frame_seq)
        }));
        Ok(index)
    }
}
