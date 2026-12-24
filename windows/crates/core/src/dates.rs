//! Timestamp text in the local time zone.
//!
//! Each function has an `_at` form that takes "now", which also fixes the time zone; the short
//! form uses the system clock and time zone.

pub use jiff::ZonedDateTime;
use jiff::{Timestamp, civil::Weekday, tz::TimeZone};

use crate::l10n::Language;

/// Two messages at least this far apart are separated by a time divider.
pub const SECTION_GAP_MS: i64 = 20 * 60 * 1000;

fn zoned(ms: i64, zone: &TimeZone) -> Option<ZonedDateTime> {
    Some(Timestamp::from_millisecond(ms).ok()?.to_zoned_datetime(zone.clone()))
}

/// Abbreviated weekday: `Th 2`…`CN`, or `Mon`…`Sun`.
fn weekday(date: &ZonedDateTime, language: Language) -> &'static str {
    let (vi, en) = match date.weekday() {
        Weekday::Monday => ("Th 2", "Mon"),
        Weekday::Tuesday => ("Th 3", "Tue"),
        Weekday::Wednesday => ("Th 4", "Wed"),
        Weekday::Thursday => ("Th 5", "Thu"),
        Weekday::Friday => ("Th 6", "Fri"),
        Weekday::Saturday => ("Th 7", "Sat"),
        Weekday::Sunday => ("CN", "Sun"),
    };
    language.pick(vi, en)
}

fn days_ago(date: &ZonedDateTime, now: &ZonedDateTime) -> i64 {
    now.date().duration_since(date.date()).as_secs() / 86_400
}

fn format(date: &ZonedDateTime, pattern: &str) -> String {
    date.strftime(pattern).to_string()
}

/// Whether two timestamps fall on the same local day.
pub fn is_same_day(a_ms: i64, b_ms: i64) -> bool {
    is_same_day_in(a_ms, b_ms, &TimeZone::system())
}

pub(crate) fn is_same_day_in(a_ms: i64, b_ms: i64, zone: &TimeZone) -> bool {
    match (zoned(a_ms, zone), zoned(b_ms, zone)) {
        (Some(a), Some(b)) => a.date() == b.date(),
        _ => false,
    }
}

/// Clock time as `HH:mm`; empty for a missing timestamp.
pub fn clock_time(ms: i64) -> String {
    if ms <= 0 {
        return String::new();
    }
    zoned(ms, &TimeZone::system()).map_or_else(String::new, |date| format(&date, "%H:%M"))
}

/// Text on a Messenger inbox row: time today, weekday this week, otherwise a date with a
/// two-digit year when it is not this year.
pub fn thread_timestamp(ms: i64, language: Language) -> String {
    thread_timestamp_at(ms, language, &ZonedDateTime::now())
}

pub fn thread_timestamp_at(ms: i64, language: Language, now: &ZonedDateTime) -> String {
    row_timestamp(ms, language, now, "%d/%m/%y")
}

/// Text on an Instagram or Zalo inbox row; like [`thread_timestamp`] with a four-digit year.
pub fn inbox_timestamp(ms: i64, language: Language) -> String {
    inbox_timestamp_at(ms, language, &ZonedDateTime::now())
}

pub fn inbox_timestamp_at(ms: i64, language: Language, now: &ZonedDateTime) -> String {
    row_timestamp(ms, language, now, "%d/%m/%Y")
}

fn row_timestamp(ms: i64, language: Language, now: &ZonedDateTime, other_year: &str) -> String {
    if ms <= 0 {
        return String::new();
    }
    let Some(date) = zoned(ms, now.time_zone()) else { return String::new() };
    if date.date() == now.date() {
        return format(&date, "%H:%M");
    }
    if (1..7).contains(&days_ago(&date, now)) {
        return weekday(&date, language).to_owned();
    }
    format(&date, if date.year() == now.year() { "%d/%m" } else { other_year })
}

/// Time of a message, and the divider above it when it starts a section.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct MessageTime {
    pub time: String,
    pub section: Option<String>,
}

/// Formats a message's time. `previous_ms` is the timestamp of the message before it.
pub fn message_time(ms: i64, previous_ms: Option<i64>, language: Language) -> MessageTime {
    message_time_at(ms, previous_ms, language, &ZonedDateTime::now())
}

pub fn message_time_at(ms: i64, previous_ms: Option<i64>, language: Language, now: &ZonedDateTime) -> MessageTime {
    if ms <= 0 {
        return MessageTime::default();
    }
    let Some(date) = zoned(ms, now.time_zone()) else { return MessageTime::default() };
    let time = format(&date, "%H:%M");
    if let Some(previous) = previous_ms.filter(|p| *p > 0 && *p <= ms)
        && ms - previous < SECTION_GAP_MS
        && is_same_day_in(previous, ms, now.time_zone())
    {
        return MessageTime { time, section: None };
    }
    let section = if date.date() == now.date() {
        time.clone()
    } else if date.year() == now.year() {
        format!("{}, {}", weekday(&date, language), format(&date, "%d/%m %H:%M"))
    } else {
        format(&date, "%d/%m/%Y %H:%M")
    };
    MessageTime { time, section: Some(section) }
}

/// Text of the tooltip over a bubble. Falls back to the message's own text without a timestamp.
pub fn hover_timestamp(ms: Option<i64>, fallback: &str, language: Language) -> Option<String> {
    hover_timestamp_at(ms, fallback, language, &ZonedDateTime::now())
}

pub fn hover_timestamp_at(ms: Option<i64>, fallback: &str, language: Language, now: &ZonedDateTime) -> Option<String> {
    let Some(date) = ms.filter(|ms| *ms > 0).and_then(|ms| zoned(ms, now.time_zone())) else {
        let fallback = fallback.trim();
        return (!fallback.is_empty()).then(|| fallback.to_owned());
    };
    let time = format(&date, "%H:%M");
    if date.date() == now.date() {
        return Some(time);
    }
    if (1..7).contains(&days_ago(&date, now)) {
        return Some(format!("{} {time}", weekday(&date, language)));
    }
    Some(format(&date, if date.year() == now.year() { "%d/%m %H:%M" } else { "%d/%m/%Y %H:%M" }))
}

/// Heading for a calendar month: `tháng 12 năm 2026` or `December 2026`. Empty for a missing
/// timestamp.
pub fn month_title(ms: i64, language: Language) -> String {
    month_title_in(ms, language, &TimeZone::system())
}

fn month_title_in(ms: i64, language: Language, zone: &TimeZone) -> String {
    let Some(date) = Some(ms).filter(|ms| *ms > 0).and_then(|ms| zoned(ms, zone)) else {
        return String::new();
    };
    match language {
        Language::Vi => format!("tháng {} năm {}", date.month(), date.year()),
        Language::En => format(&date, "%B %Y"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(text: &str) -> ZonedDateTime {
        format!("{text}[Asia/Ho_Chi_Minh]").parse().unwrap()
    }

    fn ms(text: &str) -> i64 {
        at(text).timestamp().as_millisecond()
    }

    #[test]
    fn inbox_rows() {
        let now = at("2026-07-24T12:00:00");
        let row = |text: &str, language| inbox_timestamp_at(ms(text), language, &now);
        assert_eq!(row("2026-07-24T00:05:00", Language::Vi), "00:05");
        assert_eq!(row("2026-07-23T23:59:00", Language::En), "Thu");
        assert_eq!(row("2026-07-23T23:59:00", Language::Vi), "Th 5");
        assert_eq!(row("2026-07-19T10:00:00", Language::Vi), "CN");
        assert_eq!(row("2026-07-18T10:00:00", Language::En), "Sat");
        assert_eq!(row("2026-07-17T10:00:00", Language::En), "17/07");
        assert_eq!(row("2025-12-31T10:00:00", Language::En), "31/12/2025");
        assert_eq!(thread_timestamp_at(ms("2025-12-31T10:00:00"), Language::En, &now), "31/12/25");
        // A clock ahead of ours is a date, not a weekday.
        assert_eq!(row("2026-07-25T10:00:00", Language::En), "25/07");
        assert_eq!(inbox_timestamp_at(0, Language::En, &now), "");
        assert_eq!(inbox_timestamp_at(i64::MAX, Language::En, &now), "");
    }

    #[test]
    fn message_sections() {
        let now = at("2026-07-24T12:00:00");
        let time = |text: &str, previous: Option<&str>| {
            message_time_at(ms(text), previous.map(ms), Language::En, &now)
        };
        let section = |text: &str, previous: Option<&str>| time(text, previous).section;
        assert_eq!(section("2026-07-24T10:00:00", None).as_deref(), Some("10:00"));
        assert_eq!(section("2026-07-24T10:19:59", Some("2026-07-24T10:00:00")), None);
        assert_eq!(section("2026-07-24T10:20:00", Some("2026-07-24T10:00:00")).as_deref(), Some("10:20"));
        // Midnight starts a section even within the gap.
        assert_eq!(section("2026-07-24T00:05:00", Some("2026-07-23T23:55:00")).as_deref(), Some("00:05"));
        assert_eq!(section("2026-07-22T10:00:00", None).as_deref(), Some("Wed, 22/07 10:00"));
        assert_eq!(section("2025-07-22T10:00:00", None).as_deref(), Some("22/07/2025 10:00"));
        // Out-of-order timestamps start a section.
        assert!(section("2026-07-24T10:00:00", Some("2026-07-24T10:01:00")).is_some());
        assert_eq!(time("2026-07-24T10:00:00", None).time, "10:00");
        assert_eq!(message_time_at(0, None, Language::En, &now), MessageTime::default());
    }

    #[test]
    fn hover_text() {
        let now = at("2026-07-24T12:00:00");
        let hover = |text: &str, language| hover_timestamp_at(Some(ms(text)), "", language, &now);
        assert_eq!(hover("2026-07-24T09:41:00", Language::Vi).as_deref(), Some("09:41"));
        assert_eq!(hover("2026-07-22T09:41:00", Language::Vi).as_deref(), Some("Th 4 09:41"));
        assert_eq!(hover("2026-01-02T09:41:00", Language::Vi).as_deref(), Some("02/01 09:41"));
        assert_eq!(hover("2024-01-02T09:41:00", Language::Vi).as_deref(), Some("02/01/2024 09:41"));
        assert_eq!(hover_timestamp_at(None, " 9:41 ", Language::En, &now).as_deref(), Some("9:41"));
        assert_eq!(hover_timestamp_at(Some(0), "  ", Language::En, &now), None);
    }

    #[test]
    fn month_titles_use_the_local_month() {
        let zone = at("2026-01-01T00:00:00").time_zone().clone();
        let title = |text: &str, language| month_title_in(ms(text), language, &zone);
        assert_eq!(title("2026-12-01T00:30:00", Language::Vi), "tháng 12 năm 2026");
        assert_eq!(title("2026-12-01T00:30:00", Language::En), "December 2026");
        assert_eq!(month_title_in(0, Language::En, &zone), "");
    }
}
