//! Session entry operations for establishing HOPR sessions.
//!
//! Gated behind the `node-session-entry` feature.

use futures::io::{AsyncRead, AsyncWrite};

use crate::Address;

/// Trait for establishing HOPR sessions to remote destinations.
///
/// The concrete session, configurator, target, and config types are defined
/// by the implementor (typically hopr-lib), keeping transport-level types
/// out of the API crate.
#[async_trait::async_trait]
#[auto_impl::auto_impl(&, Arc)]
pub trait HoprSessionEntryOperations: Send + Sync {
    /// An established session implementing async read/write.
    type Session: AsyncRead + AsyncWrite + Send + Unpin;
    /// Handle for controlling a session after creation (e.g. keep-alive, SURB config).
    type SessionConfigurator: Send;
    /// Describes the remote service to connect to.
    type Target: Send;
    /// Configuration for the session (routing, capabilities, etc.).
    type Config: Send;
    /// Error type for session operations.
    type Error: std::error::Error + Send + Sync + 'static;

    /// Establishes a new session to the given `destination` via the HOPR network.
    ///
    /// Returns the session (implementing [`AsyncRead`] + [`AsyncWrite`]) and a configurator
    /// for controlling the session after creation.
    ///
    /// Implementations may retry automatically on failure.
    async fn connect_to(
        &self,
        destination: Address,
        target: Self::Target,
        config: Self::Config,
    ) -> Result<(Self::Session, Self::SessionConfigurator), Self::Error>;
}

/// **Deprecated:** use [`HoprSessionEntryOperations`].
///
/// This is the same trait under its old name, not a subtrait: code that names only the old trait
/// still finds its methods and associated types, and can still implement it. Move to the new name
/// when convenient; the alias stays for the 6.x line.
///
/// A `use` cannot carry `#[deprecated]`, so the compiler does not warn about this name.
pub use self::HoprSessionEntryOperations as HoprSessionClientOperations;
