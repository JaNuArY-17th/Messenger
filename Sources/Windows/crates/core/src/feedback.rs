//! Portable feedback report builder for GitHub Issues (counterpart of `FeedbackService.swift`).
use crate::api::encode;

pub const DEFAULT_REPO: &str = "JaNuArY-17th/Messenger";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FeedbackKind {
    Bug,
    Feature,
    Question,
}

impl FeedbackKind {
    pub fn label(self) -> &'static str {
        match self {
            Self::Bug => "bug",
            Self::Feature => "enhancement",
            Self::Question => "question",
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct FeedbackDraft {
    pub title: String,
    pub body: String,
    pub app_version: String,
    pub os_version: String,
    pub active_provider: String,
    pub recent_errors: Vec<String>,
}

impl FeedbackDraft {
    pub fn markdown_body(&self) -> String {
        let mut out = String::new();
        out.push_str(self.body.trim());
        out.push_str("\n\n---\n### Environment\n");
        out.push_str("- Platform: Windows\n");
        if !self.app_version.trim().is_empty() {
            out.push_str(&format!("- App version: {}\n", self.app_version.trim()));
        }
        if !self.os_version.trim().is_empty() {
            out.push_str(&format!("- OS version: {}\n", self.os_version.trim()));
        }
        if !self.active_provider.trim().is_empty() {
            out.push_str(&format!("- Active provider: {}\n", self.active_provider.trim()));
        }
        if !self.recent_errors.is_empty() {
            out.push_str("\n### Recent Backend Errors\n```\n");
            for line in self.recent_errors.iter().take(10) {
                out.push_str(line.trim());
                out.push('\n');
            }
            out.push_str("```\n");
        }
        out
    }

    pub fn github_issue_url(&self, repo: &str, kind: FeedbackKind) -> String {
        let repo = if repo.trim().is_empty() { DEFAULT_REPO } else { repo.trim() };
        let title = encode(self.title.trim());
        let body = encode(&self.markdown_body());
        let label = encode(kind.label());
        format!("https://github.com/{repo}/issues/new?labels={label}&title={title}&body={body}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_github_issue_url_with_environment() {
        let draft = FeedbackDraft {
            title: "Crash on Windows".into(),
            body: "Steps to reproduce".into(),
            app_version: "1.0.3".into(),
            os_version: "Windows 11".into(),
            active_provider: "zalo".into(),
            recent_errors: vec!["timeout".into()],
        };
        let url = draft.github_issue_url("", FeedbackKind::Bug);
        assert!(url.starts_with("https://github.com/JaNuArY-17th/Messenger/issues/new?labels=bug"));
        assert!(url.contains("Crash%20on%20Windows"));
        assert!(url.contains("Windows%2011"));
        assert!(url.contains("timeout"));
    }
}
