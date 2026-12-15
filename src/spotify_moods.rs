//! Home's shelves while Spotify is the service, by the hour and the day of the week,
//! of Spotify's own playlists: after Cyder's `moods.rs`, with its `home-moods.json`
//! (`spotify_moods.json` here). Names and covers come from each playlist's embed page.

use std::collections::HashMap;

use serde::Deserialize;

const BUNDLED: &str = include_str!("spotify_moods.json");

#[derive(Clone, Debug, Deserialize)]
pub struct Mood {
    pub title: String,
    pub playlists: Vec<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct Moods {
    pub moods: HashMap<String, Mood>,
    /// Take turns a day at a time, three at once.
    pub extras: Vec<String>,
}

impl Moods {
    pub fn bundled() -> Self {
        serde_json::from_str(BUNDLED).expect("spotify_moods.json")
    }

    /// Now's shelves, in the page's order: the moment's, what's hot, and three that take
    /// turns by the day. `local_secs`: Unix seconds in local time. A key the file lacks is left out.
    pub fn for_now(&self, local_secs: i64) -> Vec<Mood> {
        let day = local_secs.div_euclid(86_400) as usize;
        let hour = local_secs.rem_euclid(86_400) as u64 / 3600;
        // 1 January 1970 was a Thursday.
        let weekday = (day as u64 + 4) % 7;
        let extras = (0..3.min(self.extras.len())).map(|i| self.extras[(day + i) % self.extras.len()].as_str());
        [moment(weekday, hour), "em_alta"].into_iter().chain(extras).filter_map(|key| self.moods.get(key).cloned()).collect()
    }
}

/// The key of the moment's shelf. `weekday`: 0 is Sunday.
fn moment(weekday: u64, hour: u64) -> &'static str {
    match (weekday, hour) {
        (5, 17..) | (6, ..4) => "sextou",
        (6, 12..) | (0, ..4) => "sabado",
        _ if !(5..23).contains(&hour) => "dormir",
        _ if hour < 11 => "manha",
        (0 | 6, _) if hour < 18 => "fim_de_semana",
        _ if hour < 18 => "foco",
        _ => "noite",
    }
}

/// A shelf's playlists in the day's order: starting somewhere else each day.
pub fn of_day(playlists: &[String], local_secs: i64) -> Vec<String> {
    let start = local_secs.div_euclid(86_400) as usize % playlists.len().max(1);
    playlists[start..].iter().chain(&playlists[..start]).cloned().collect()
}

/// Now in local time, as Unix seconds.
pub fn local_secs() -> i64 {
    crate::unix_secs() as i64 + i64::from(crate::ytmapi::utc_offset_minutes()) * 60
}

#[cfg(test)]
mod tests {
    use super::*;

    // Friday 30 October 2026, 00:00 UTC.
    const FRIDAY: i64 = 1_793_318_400;

    fn title(secs: i64) -> String {
        Moods::bundled().for_now(secs)[0].title.clone()
    }

    #[test]
    fn moment_follows_hour_and_weekday() {
        assert_eq!(title(FRIDAY + 8 * 3600), "Para começar o dia");
        assert_eq!(title(FRIDAY + 14 * 3600), "Para focar");
        assert_eq!(title(FRIDAY + 20 * 3600), "Sextou!");
        assert_eq!(title(FRIDAY + 86_400 + 2 * 3600), "Sextou!");
        assert_eq!(title(FRIDAY + 86_400 + 21 * 3600), "Sábado à noite");
        assert_eq!(title(FRIDAY + 2 * 86_400 + 15 * 3600), "Fim de semana em casa");
        assert_eq!(title(FRIDAY + 3 * 86_400 + 20 * 3600), "Para relaxar à noite");
        assert_eq!(title(FRIDAY + 3 * 86_400 + 23 * 3600), "Para dormir");
    }

    #[test]
    fn extras_and_order_change_by_day() {
        let moods = Moods::bundled();
        let titles = |secs| moods.for_now(secs).into_iter().map(|m| m.title).collect::<Vec<_>>();
        let (today, tomorrow) = (titles(FRIDAY), titles(FRIDAY + 86_400));
        assert_eq!(today.len(), 5);
        assert_ne!(today[2..], tomorrow[2..]);
        let treino = &moods.moods["treino"].playlists;
        assert_ne!(of_day(treino, FRIDAY), of_day(treino, FRIDAY + 86_400));
        assert_eq!(of_day(treino, FRIDAY).len(), treino.len());
    }
}
