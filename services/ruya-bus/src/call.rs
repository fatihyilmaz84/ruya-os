//! A call to another service: given up on in time, and the name of the error it was answered with.

use std::future::Future;
use std::time::Duration;

use zbus::names::ErrorName;

use zbus::DBusError;

/// `work`'s result, or `None` when it takes longer than `limit`.
pub async fn within<T>(limit: Duration, work: impl Future<Output = T>) -> Option<T> {
    futures_lite::future::or(async { Some(work.await) }, async {
        async_io::Timer::after(limit).await;
        None
    })
    .await
}

/// The answer of `call`, or an error sentence when it fails or takes longer than `limit`.
pub async fn ask_within<T>(
    limit: Duration,
    call: impl Future<Output = zbus::Result<T>>,
) -> Result<T, String> {
    within(limit, call)
        .await
        .ok_or_else(|| format!("no answer in {} s", limit.as_secs_f32()))?
        .map_err(|err| err.to_string())
}

/// The name of the D-Bus error a call was answered with; `None` for a failure that is no reply (a broken
/// connection, a reply that cannot be read). zbus hands a name that `fdo::Error` knows as `Error::FDO` and any other
/// as `Error::MethodError` (RUY-2409): ask here, never match one of the two.
pub fn error_name(err: &zbus::Error) -> Option<ErrorName<'_>> {
    match err {
        zbus::Error::MethodError(name, _, _) => Some(name.as_ref()),
        zbus::Error::FDO(reply) => Some(reply.name()),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_lite::future::{block_on, pending};

    #[test]
    fn the_name_of_an_error_reply_is_read_whether_zbus_knows_it_or_not() {
        let call = zbus::Message::method_call("/", "Get")
            .build(&())
            .expect("a call");
        for name in [
            "org.freedesktop.DBus.Error.UnknownObject",
            "org.freedesktop.DBus.Error.Spawn.ServiceNotFound",
            "org.bluez.Error.DoesNotExist",
        ] {
            let reply = zbus::Message::error(&call.header(), name).build(&("gone",));
            let err = zbus::Error::from(reply.expect("a reply"));
            assert_eq!(error_name(&err).as_deref(), Some(name), "{err:?}");
        }
        assert!(error_name(&zbus::Error::InvalidReply).is_none());
    }

    #[test]
    fn an_answer_in_time_is_handed_on_and_an_error_is_a_sentence() {
        let limit = Duration::from_secs(5);
        assert_eq!(block_on(ask_within(limit, async { Ok(7) })), Ok(7));
        let failed = async { Err::<u8, _>(zbus::Error::Failure("ServiceUnknown".to_owned())) };
        let failed = block_on(ask_within(limit, failed));
        assert!(failed.is_err_and(|e| e.contains("ServiceUnknown")));
        let late = block_on(ask_within(
            Duration::from_millis(50),
            pending::<zbus::Result<u8>>(),
        ));
        assert!(late.is_err_and(|e| e.starts_with("no answer in")));
    }
}
