use std::time::Duration;

use bytes::BytesMut;
use riflo_core::{
    AbrConfig, AbrController, AbrMeasurement, CompletedFrame, CongestionSignal, CursorBitmap,
    CursorCache, CursorEncodeState, Fragmenter, InsertOutcome, Reassembler, ReassemblerConfig,
    SessionEvent, SessionState, SessionStateMachine,
};
use riflo_core::{CoreError, EncodedFrameRef};
use riflo_protocol::{Codec, parse_video_fragment};

fn encode_frame<'a>(seq: u32, len: usize, payload: &'a [u8]) -> EncodedFrameRef<'a> {
    EncodedFrameRef {
        frame_seq: seq,
        capture_ts_ns: 1_000,
        codec: Codec::Hevc,
        stream_id: 0,
        keyframe: seq == 1,
        payload: &payload[..len],
    }
}

#[test]
fn fragmenter_splits_and_reassembler_restores_exact_frame() {
    let stride = 1100;
    let fragmenter = Fragmenter::new(stride).expect("fragmenter");
    let mut reassembler = Reassembler::new(ReassemblerConfig {
        fragment_stride: stride,
        ..ReassemblerConfig::default()
    });
    let source: Vec<u8> = (0..5000_u32).map(|i| (i % 251) as u8).collect();
    let frame = encode_frame(1, source.len(), &source);
    let count = fragmenter.fragment_count_for(source.len()).expect("count");
    assert_eq!(count, 5);
    let mut wire = BytesMut::new();
    let mut completed_slot = None;
    for index in 0..count {
        fragmenter
            .write_fragment(frame, index, &mut wire)
            .expect("write fragment");
        let parsed = parse_video_fragment(&wire).expect("parse fragment");
        let outcome = reassembler.insert(parsed, 10_000).expect("insert");
        if index + 1 == count {
            match outcome {
                InsertOutcome::Complete { slot } => completed_slot = Some(slot),
                other => panic!("expected completion, got {other:?}"),
            }
        } else {
            assert_eq!(outcome, InsertOutcome::Incomplete);
        }
    }
    let slot = completed_slot.expect("completed slot");
    let completed: CompletedFrame = reassembler.completed_frame(slot).expect("completed frame");
    assert_eq!(completed.frame_seq, 1);
    assert_eq!(completed.len, source.len());
    assert!(completed.keyframe);
    assert_eq!(reassembler.frame_bytes(slot).expect("bytes"), &source[..]);
    reassembler.release_slot(slot).expect("release");
}

#[test]
fn reassembler_handles_out_of_order_and_duplicates() {
    let stride = 100;
    let fragmenter = Fragmenter::new(stride).expect("fragmenter");
    let mut reassembler = Reassembler::new(ReassemblerConfig {
        fragment_stride: stride,
        ..ReassemblerConfig::default()
    });
    let source: Vec<u8> = (0..250_u32).map(|i| i as u8).collect();
    let frame = encode_frame(3, source.len(), &source);
    let count = fragmenter.fragment_count_for(source.len()).expect("count");
    assert_eq!(count, 3);
    let mut wire = BytesMut::new();
    let mut fragments = Vec::new();
    for index in 0..count {
        fragmenter
            .write_fragment(frame, index, &mut wire)
            .expect("write");
        fragments.push(wire.clone());
    }
    let mut outcome = InsertOutcome::Incomplete;
    for wire in fragments.iter().rev() {
        let parsed = parse_video_fragment(wire).expect("parse");
        outcome = reassembler.insert(parsed, 20_000).expect("insert");
    }
    assert!(matches!(outcome, InsertOutcome::Complete { .. }));
    if let InsertOutcome::Complete { slot } = outcome {
        assert_eq!(reassembler.frame_bytes(slot).expect("bytes"), &source[..]);
    }
    let parsed = parse_video_fragment(&fragments[0]).expect("parse");
    assert_eq!(
        reassembler
            .insert(parsed, 21_000)
            .expect("duplicate insert"),
        InsertOutcome::Duplicate
    );
}

#[test]
fn reassembler_expires_incomplete_frames_for_pli() {
    let stride = 100;
    let fragmenter = Fragmenter::new(stride).expect("fragmenter");
    let mut reassembler = Reassembler::new(ReassemblerConfig {
        fragment_stride: stride,
        max_frame_age_ns: 1_000_000,
        ..ReassemblerConfig::default()
    });
    let source = vec![9_u8; 250];
    let frame = encode_frame(11, source.len(), &source);
    let mut wire = BytesMut::new();
    fragmenter
        .write_fragment(frame, 0, &mut wire)
        .expect("write");
    let parsed = parse_video_fragment(&wire).expect("parse");
    assert_eq!(
        reassembler.insert(parsed, 0).expect("insert"),
        InsertOutcome::Incomplete
    );
    assert!(reassembler.expired_frames(500_000).is_empty());
    let expired = reassembler.expired_frames(2_000_000);
    assert_eq!(expired, vec![11]);
    assert_eq!(reassembler.active_incomplete_count(), 0);
}

#[test]
fn reassembler_rejects_wrong_stride_fragment() {
    let mut reassembler = Reassembler::new(ReassemblerConfig {
        fragment_stride: 100,
        ..ReassemblerConfig::default()
    });
    let payload = vec![1_u8; 90];
    let fragment = riflo_protocol::VideoFragmentRef {
        frame_seq: 1,
        fragment_index: 0,
        fragment_count: 2,
        capture_ts_ns: 0,
        codec: Codec::Hevc,
        stream_id: 0,
        keyframe: false,
        last_fragment: false,
        payload: &payload,
    };
    assert!(matches!(
        reassembler.insert(fragment, 0),
        Err(CoreError::FragmentMetadataMismatch)
    ));
}

#[test]
fn abr_decreases_immediately_on_loss_and_recovers_gradually() {
    let mut abr = AbrController::new(AbrConfig::default());
    let start = abr.decision().target_bitrate;
    let lossy = AbrMeasurement {
        loss_permille: Some(50),
        ..AbrMeasurement::default()
    };
    let decision = abr.update(lossy, Duration::from_millis(150));
    assert_eq!(decision.signal, CongestionSignal::Loss);
    assert!(decision.target_bitrate < start);
    assert!(decision.bitrate_changed);
    assert_eq!(decision.fps, 120);

    let decision = abr.update(lossy, Duration::from_millis(150));
    assert_eq!(decision.fps, 60, "second congested interval drops fps tier");
    assert!(decision.fps_changed);

    let clean = AbrMeasurement {
        loss_permille: Some(0),
        jitter_us: Some(1_000),
        ..AbrMeasurement::default()
    };
    let mut recovered_fps = 60;
    for _ in 0..20 {
        recovered_fps = abr.update(clean, Duration::from_millis(150)).fps;
    }
    assert_eq!(recovered_fps, 120);
}

#[test]
fn abr_never_exceeds_bounds() {
    let mut abr = AbrController::new(AbrConfig::default());
    let clean = AbrMeasurement::default();
    for _ in 0..200 {
        abr.update(clean, Duration::from_millis(100));
    }
    assert_eq!(abr.decision().target_bitrate, 40_000_000);
    let lossy = AbrMeasurement {
        loss_permille: Some(100),
        ..AbrMeasurement::default()
    };
    for _ in 0..200 {
        abr.update(lossy, Duration::from_millis(100));
    }
    assert_eq!(abr.decision().target_bitrate, 500_000);
    assert_eq!(abr.decision().fps, 30);
}

#[test]
fn abr_jitter_alone_triggers_congestion() {
    let mut abr = AbrController::new(AbrConfig::default());
    let decision = abr.update(
        AbrMeasurement {
            jitter_us: Some(20_000),
            ..AbrMeasurement::default()
        },
        Duration::from_millis(100),
    );
    assert_eq!(decision.signal, CongestionSignal::Jitter);
}

#[test]
fn session_happy_path_and_reconnect() {
    let mut sm = SessionStateMachine::new();
    assert_eq!(sm.state(), SessionState::Idle);
    for (event, expected) in [
        (SessionEvent::StartDiscovery, SessionState::Discovering),
        (SessionEvent::PeerFound, SessionState::Connecting),
        (SessionEvent::Connected, SessionState::Authenticating),
        (SessionEvent::Authenticated, SessionState::Negotiating),
        (SessionEvent::Negotiated, SessionState::Streaming),
    ] {
        assert_eq!(sm.apply(event).expect("transition"), expected);
    }
    assert!(sm.state().is_active_media());
    assert_eq!(
        sm.apply(SessionEvent::ConnectionLost).expect("lost"),
        SessionState::Reconnecting
    );
    assert_eq!(
        sm.apply(SessionEvent::RetryConnect).expect("retry"),
        SessionState::Connecting
    );
    assert_eq!(
        sm.apply(SessionEvent::UserClose)
            .expect("cancel connecting"),
        SessionState::Closed
    );
}

#[test]
fn session_user_close_from_streaming() {
    let mut sm = SessionStateMachine::new();
    for event in [
        SessionEvent::StartDiscovery,
        SessionEvent::PeerFound,
        SessionEvent::Connected,
        SessionEvent::Authenticated,
        SessionEvent::Negotiated,
    ] {
        sm.apply(event).expect("transition");
    }
    assert_eq!(
        sm.apply(SessionEvent::UserClose).expect("close"),
        SessionState::Closing
    );
    assert_eq!(
        sm.apply(SessionEvent::CloseComplete).expect("closed"),
        SessionState::Closed
    );
}

#[test]
fn cursor_bitmap_hash_dedup_and_cache() {
    let rgba = vec![128_u8; 16 * 16 * 4];
    let bitmap = CursorBitmap::new(16, 16, 0, 0, rgba).expect("bitmap");
    let hash = bitmap.hash();
    let mut state = CursorEncodeState::default();
    let (first_hash, needs) = state.needs_bitmap(&bitmap);
    assert_eq!(first_hash, hash);
    assert!(needs);
    let (_, needs_again) = state.needs_bitmap(&bitmap);
    assert!(!needs_again, "same bitmap must only send hash reference");

    let mut cache = CursorCache::new(2);
    cache.insert(bitmap.clone());
    assert!(cache.contains(hash));
    assert_eq!(cache.get(hash).expect("cached").width, 16);
}

#[test]
fn cursor_cache_evicts_oldest() {
    let mut cache = CursorCache::new(1);
    let first = CursorBitmap::new(16, 16, 0, 0, vec![1; 16 * 16 * 4]).expect("b1");
    let second = CursorBitmap::new(16, 16, 0, 0, vec![2; 16 * 16 * 4]).expect("b2");
    let first_hash = cache.insert(first);
    cache.insert(second);
    assert!(!cache.contains(first_hash));
    assert_eq!(cache.len(), 1);
}

#[test]
fn cursor_bitmap_rejects_wrong_size() {
    assert!(CursorBitmap::new(16, 16, 0, 0, vec![0; 10]).is_err());
    assert!(CursorBitmap::new(0, 16, 0, 0, vec![]).is_err());
}
