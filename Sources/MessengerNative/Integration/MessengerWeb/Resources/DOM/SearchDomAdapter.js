// DOM reads for remote people and conversation search results.
  function scrapeSearchResults() {
    const listbox = document.querySelector(META_SELECTORS.listbox);
    if (!listbox) return [];
    const options = Array.from(listbox.querySelectorAll(META_SELECTORS.option));
    const results = [];
    for (let i = 0; i < options.length && results.length < 15; i++) {
      const opt = options[i];
      const text = cleanText(extractTextWithEmoji(opt));
      if (!text) continue;
      let avatarURL = null;
      const img = opt.querySelector(META_SELECTORS.img);
      if (img) avatarURL = img.getAttribute("src") || null;
      results.push({
        index: i,
        title: text,
        avatarURL
      });
    }
    return results;
  }
