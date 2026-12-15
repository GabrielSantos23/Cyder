//! Error reports through Sentry, only when the user agrees (Settings › About; the
//! earlier Cyder's choice carries over). Errors logged by the app and crashes go, with
//! the app and system versions. Before leaving, each report loses the computer name,
//! the Windows user, the home folder, the Soloist key and Spotify ids.
use std::collections::HashSet;
use std::sync::{Arc, Mutex};

use sentry::protocol::Event;

/// The Sentry project (not a secret: every app that reports carries it).
/// `CYDER_SENTRY_DSN` at build time swaps it; empty turns reports off.
const DSN: &str = match option_env!("CYDER_SENTRY_DSN") {
    Some(dsn) => dsn,
    None => "https://eb9d61752f75d89da11cf5e00522b076@o4512358244876288.ingest.us.sentry.io/4512358294290432",
};
/// Per launch: an error that repeats every song doesn't use up the free plan.
const MAX_EVENTS: usize = 20;

static CLIENT: Mutex<Option<sentry::ClientInitGuard>> = Mutex::new(None);
static SENT: Mutex<Option<HashSet<String>>> = Mutex::new(None);

/// Turns sending on or off right away.
pub fn set(on: bool) {
    let mut client = CLIENT.lock().unwrap_or_else(|e| e.into_inner());
    if !on || DSN.is_empty() {
        // Dropping the guard closes the client: nothing more is sent.
        *client = None;
        return;
    }
    if client.is_none() {
        let mut options = sentry::ClientOptions::default();
        options.release = Some(concat!("cyder@", env!("CARGO_PKG_VERSION")).into());
        options.send_default_pii = false;
        options.max_breadcrumbs = 0;
        options.before_send = Some(Arc::new(clean));
        *client = Some(sentry::init((DSN, options)));
    }
}

/// Waits for queued reports (the app is closing on a panic).
pub fn flush() {
    if let Some(client) = sentry::Hub::current().client() {
        client.flush(Some(std::time::Duration::from_secs(2)));
    }
}

/// Logged errors from the app become reports; other crates' errors (retried
/// connections and the like) stay in the log only.
pub fn logger(dest: env_logger::Logger) -> impl log::Log {
    sentry_log::SentryLogger::with_dest(dest).filter(|md| match md.level() {
        log::Level::Error if md.target().starts_with("cyder") => sentry_log::LogFilter::Event,
        _ => sentry_log::LogFilter::Ignore,
    })
}

fn clean(mut event: Event<'static>) -> Option<Event<'static>> {
    let secrets = Secrets::now();
    event.server_name = None;
    event.user = None;
    event.message = event.message.map(|m| secrets.scrub(&m));
    if let Some(entry) = event.logentry.as_mut() {
        entry.message = secrets.scrub(&entry.message);
    }
    for e in event.exception.values.iter_mut() {
        e.value = e.value.as_deref().map(|v| secrets.scrub(v));
    }
    // The same error once per launch, and at most MAX_EVENTS.
    let key: String = event.message.as_deref().or(event.logentry.as_ref().map(|l| l.message.as_str())).unwrap_or_default().chars().take(80).collect();
    let mut sent = SENT.lock().unwrap_or_else(|e| e.into_inner());
    let sent = sent.get_or_insert_with(HashSet::new);
    (sent.len() < MAX_EVENTS && sent.insert(key)).then_some(event)
}

/// What must not leave the computer.
struct Secrets {
    home: Option<String>,
    user: Option<String>,
    soloist_key: Option<String>,
}

impl Secrets {
    fn now() -> Self {
        let env = |k| std::env::var(k).ok().filter(|v: &String| v.len() > 2);
        let soloist_key = crate::vault::get(crate::soloist::VAULT, &crate::data_dir()).and_then(|k| String::from_utf8(k).ok()).filter(|k| k.len() > 2);
        Secrets { home: env("USERPROFILE").or_else(|| env("HOME")), user: env("USERNAME").or_else(|| env("USER")), soloist_key }
    }

    fn scrub(&self, text: &str) -> String {
        let mut out = text.to_string();
        if let Some(key) = &self.soloist_key {
            out = out.replace(key.as_str(), "<key>");
        }
        if let Some(home) = &self.home {
            out = out.replace(home.as_str(), "~").replace(&home.replace('\\', "/"), "~");
        }
        if let Some(user) = &self.user {
            out = out.replace(user.as_str(), "<user>");
        }
        scrub_spotify_ids(&out)
    }
}

/// "spotify:track:7E8rNzgr0EmLgH0Vx6jcGH" → "spotify:track:…": what the user listens to stays here.
fn scrub_spotify_ids(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find("spotify:") {
        let (before, after) = rest.split_at(at + "spotify:".len());
        out.push_str(before);
        let kind_len = after.find(|c: char| !c.is_ascii_alphabetic()).unwrap_or(after.len());
        let (kind, tail) = after.split_at(kind_len);
        out.push_str(kind);
        match tail.strip_prefix(':') {
            Some(id) => {
                let id_len = id.find(|c: char| !c.is_ascii_alphanumeric()).unwrap_or(id.len());
                out.push_str(":…");
                rest = &id[id_len..];
            }
            None => rest = tail,
        }
    }
    out.push_str(rest);
    out
}

#[cfg(test)]
mod tests {
    #[test]
    fn scrubs() {
        assert_eq!(super::scrub_spotify_ids("unable to load <SpotifyUri(\"spotify:track:7E8rNzgr0EmLgH0Vx6jcGH\")>: ()"), "unable to load <SpotifyUri(\"spotify:track:…\")>: ()");
        assert_eq!(super::scrub_spotify_ids("spotify:user:someone:collection and spotify:"), "spotify:user:…:collection and spotify:");
        let s = super::Secrets { home: Some(r"C:\Users\gabs".into()), user: Some("gabs".into()), soloist_key: Some("abc123xyz".into()) };
        assert_eq!(s.scrub(r"C:\Users\gabs\AppData --api-key abc123xyz C:/Users/gabs/x"), r"~\AppData --api-key <key> ~/x");
    }
}
