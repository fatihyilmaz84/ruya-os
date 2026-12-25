//! A call to another service that is given up on in time.

use std::future::Future;
use std::time::Duration;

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

#[cfg(test)]
mod tests {
    use super::*;
    use futures_lite::future::{block_on, pending};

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
