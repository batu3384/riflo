use crate::{CoreError, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionState {
    Idle,
    Discovering,
    Connecting,
    Authenticating,
    Negotiating,
    Streaming,
    Reconnecting,
    Closing,
    Closed,
    Failed,
}

impl SessionState {
    pub const fn name(self) -> &'static str {
        match self {
            Self::Idle => "idle",
            Self::Discovering => "discovering",
            Self::Connecting => "connecting",
            Self::Authenticating => "authenticating",
            Self::Negotiating => "negotiating",
            Self::Streaming => "streaming",
            Self::Reconnecting => "reconnecting",
            Self::Closing => "closing",
            Self::Closed => "closed",
            Self::Failed => "failed",
        }
    }

    pub const fn is_active_media(self) -> bool {
        matches!(self, Self::Streaming)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionEvent {
    StartDiscovery,
    PeerFound,
    DiscoveryFailed,
    Connected,
    Authenticated,
    Negotiated,
    StreamStarted,
    ConnectionLost,
    RetryConnect,
    UserClose,
    CloseComplete,
    FatalError,
}

pub struct SessionStateMachine {
    state: SessionState,
}

impl Default for SessionStateMachine {
    fn default() -> Self {
        Self::new()
    }
}

impl SessionStateMachine {
    pub const fn new() -> Self {
        Self {
            state: SessionState::Idle,
        }
    }

    pub const fn state(&self) -> SessionState {
        self.state
    }

    pub fn apply(&mut self, event: SessionEvent) -> Result<SessionState> {
        use SessionEvent as E;
        use SessionState as S;
        let next = match (self.state, event) {
            (S::Idle, E::StartDiscovery) => S::Discovering,
            (S::Discovering, E::PeerFound) => S::Connecting,
            (S::Discovering, E::DiscoveryFailed) => S::Failed,
            (S::Connecting, E::Connected) => S::Authenticating,
            (S::Authenticating, E::Authenticated) => S::Negotiating,
            (S::Negotiating, E::Negotiated) => S::Streaming,
            (S::Streaming, E::ConnectionLost) => S::Reconnecting,
            (S::Reconnecting, E::RetryConnect) => S::Connecting,
            (S::Reconnecting, E::Connected) => S::Authenticating,
            (S::Streaming | S::Reconnecting | S::Negotiating, E::UserClose) => S::Closing,
            (S::Closing, E::CloseComplete) => S::Closed,
            (S::Discovering | S::Connecting | S::Authenticating, E::UserClose) => S::Closed,
            (
                S::Discovering
                | S::Connecting
                | S::Authenticating
                | S::Negotiating
                | S::Streaming
                | S::Reconnecting,
                E::FatalError,
            ) => S::Failed,
            (state, _) => {
                return Err(CoreError::InvalidSessionTransition {
                    from: state.name(),
                    to: event_name(event),
                });
            }
        };
        self.state = next;
        Ok(next)
    }
}

const fn event_name(event: SessionEvent) -> &'static str {
    match event {
        SessionEvent::StartDiscovery => "start_discovery",
        SessionEvent::PeerFound => "peer_found",
        SessionEvent::DiscoveryFailed => "discovery_failed",
        SessionEvent::Connected => "connected",
        SessionEvent::Authenticated => "authenticated",
        SessionEvent::Negotiated => "negotiated",
        SessionEvent::StreamStarted => "stream_started",
        SessionEvent::ConnectionLost => "connection_lost",
        SessionEvent::RetryConnect => "retry_connect",
        SessionEvent::UserClose => "user_close",
        SessionEvent::CloseComplete => "close_complete",
        SessionEvent::FatalError => "fatal_error",
    }
}
