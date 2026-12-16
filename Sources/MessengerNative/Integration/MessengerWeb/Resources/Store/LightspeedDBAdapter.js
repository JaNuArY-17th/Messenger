// Lightspeed IndexedDB (ReStore) adapter & schema probe.
// Captures Meta's local Lightspeed/E2EE IndexedDB handle at document start and exposes
// structured backend-like queries (threads, messages, reactions, attachments, read receipts)
// without relying on DOM layout geometry or React virtualization.

const LIGHTSPEED_ADAPTER = (() => {
  const TARGET_STORES = {
    threads: ["threads"],
    messages: ["messages"],
    contacts: ["contacts"],
    reactions: ["reactions", "reactions_v2"],
    attachments: ["attachments"],
    participants: ["participants", "thread_participants"]
  };

  let capturedDB = null;
  let capturedDBName = null;
  let capturedReStore = null;
  let capturedRouter = null;
  let reStoreSubscribed = false;
  let resolvedStores = {};
  let mutationListeners = new Set();
  let dirtyStores = new Set();
  let mutationTimer = null;
  let discoveryInFlight = null;

  // In-memory caches invalidated automatically by ReStore commit events
  let cachedContactsIndex = null;
  let cachedContactsAt = 0;
  let threadKeyByFbid = new Map();

  function looksLikeCometRouter(obj) {
    if (!obj || typeof obj !== "object") return null;
    if (
      typeof obj.go === "function" &&
      (typeof obj.replace === "function" ||
        typeof obj.preloadRoute === "function" ||
        typeof obj.goBack === "function" ||
        typeof obj.goTo === "function")
    ) {
      return obj;
    }
    return null;
  }

  function discoverCometRouter() {
    if (capturedRouter) return capturedRouter;
    const roots = [
      document.querySelector('[id^="mount_0_0"]'),
      document.querySelector('[role="main"]'),
      document.querySelector('[role="navigation"]'),
      document.body
    ].filter(Boolean);

    const visited = new Set();
    const queue = [];

    for (const el of roots) {
      const fiberKey = Object.keys(el).find(
        (k) => k.startsWith("__reactFiber$") || k.startsWith("__reactInternalInstance$") || k.startsWith("__reactContainer$")
      );
      if (fiberKey && el[fiberKey]) {
        queue.push(el[fiberKey]);
        let parent = el[fiberKey].return;
        let up = 0;
        while (parent && up < 80) {
          queue.push(parent);
          parent = parent.return;
          up++;
        }
      }
    }

    let steps = 0;
    while (queue.length > 0 && steps < 4000) {
      const fiber = queue.shift();
      if (!fiber || typeof fiber !== "object" || visited.has(fiber)) continue;
      visited.add(fiber);
      steps++;

      const candidates = [
        fiber.memoizedProps && fiber.memoizedProps.value,
        fiber.pendingProps && fiber.pendingProps.value,
        fiber.memoizedProps && fiber.memoizedProps.dispatcher,
        fiber.memoizedState && fiber.memoizedState.memoizedState
      ];
      for (const c of candidates) {
        const found = looksLikeCometRouter(c);
        if (found) {
          capturedRouter = found;
          return found;
        }
      }
      if (fiber.child) queue.push(fiber.child);
      if (fiber.sibling) queue.push(fiber.sibling);
    }
    return null;
  }

  function navigateSPA(href) {
    if (!href || typeof href !== "string" || !href.startsWith("/")) return false;
    const router = discoverCometRouter();
    if (router && typeof router.go === "function") {
      try {
        router.go(href, {});
        return true;
      } catch (_) {
        try {
          router.go(href);
          return true;
        } catch (_) {}
      }
    }
    return false;
  }

  function looksLikeReStore(obj) {
    if (!obj || typeof obj !== "object") return false;
    const t = obj.tables || obj.table;
    if (t && typeof t === "object" && (t.threads || t.messages || t.contacts)) {
      return obj;
    }
    if (obj.db && obj.db.tables && (obj.db.tables.threads || obj.db.tables.messages)) {
      return obj.db;
    }
    return null;
  }

  function attachReStoreCommitListener(reStore) {
    if (!reStore || reStoreSubscribed) return;
    try {
      if (typeof reStore.subscribeToCommit === "function") {
        reStore.subscribeToCommit((commit) => {
          try {
            if (commit && commit.tables && typeof commit.tables === "object") {
              for (const tName of Object.keys(commit.tables)) {
                if (tName === "contacts") cachedContactsIndex = null;
                notifyMutation(tName);
              }
            } else {
              cachedContactsIndex = null;
              notifyMutation("messages");
              notifyMutation("threads");
            }
          } catch (_) {
            notifyMutation("messages");
          }
        });
        reStoreSubscribed = true;
      }
    } catch (_) {}
  }

  function discoverReStoreFromReactFiber() {
    if (capturedReStore && !capturedReStore.isClosed) return capturedReStore;
    capturedReStore = null;
    reStoreSubscribed = false;
    const roots = [
      document.querySelector('[id^="mount_0_0"]'),
      document.querySelector('[role="main"]'),
      document.querySelector('[role="navigation"]'),
      document.body
    ].filter(Boolean);

    const visited = new Set();
    const queue = [];

    for (const el of roots) {
      const fiberKey = Object.keys(el).find(
        (k) => k.startsWith("__reactFiber$") || k.startsWith("__reactInternalInstance$") || k.startsWith("__reactContainer$")
      );
      if (fiberKey && el[fiberKey]) {
        queue.push(el[fiberKey]);
        let parent = el[fiberKey].return;
        let up = 0;
        while (parent && up < 80) {
          queue.push(parent);
          parent = parent.return;
          up++;
        }
      }
    }

    let steps = 0;
    while (queue.length > 0 && steps < 4000) {
      const fiber = queue.shift();
      if (!fiber || typeof fiber !== "object" || visited.has(fiber)) continue;
      visited.add(fiber);
      steps++;

      const candidates = [
        fiber.memoizedProps && fiber.memoizedProps.value,
        fiber.pendingProps && fiber.pendingProps.value,
        fiber.stateNode,
        fiber.memoizedState && fiber.memoizedState.memoizedState
      ];
      for (const c of candidates) {
        const found = looksLikeReStore(c);
        if (found) {
          capturedReStore = found;
          attachReStoreCommitListener(found);
          notifyMutation("attach");
          return found;
        }
      }

      if (fiber.child) queue.push(fiber.child);
      if (fiber.sibling) queue.push(fiber.sibling);
    }
    return null;
  }

  function extractValuesFromCollection(col, maxRows) {
    if (!col) return [];
    if (Array.isArray(col)) return col.slice(0, maxRows);
    if (col instanceof Map) {
      const out = [];
      for (const v of col.values()) {
        out.push(v);
        if (out.length >= maxRows) break;
      }
      return out;
    }
    if (typeof col.values === "function") {
      try {
        const out = [];
        for (const v of col.values()) {
          out.push(v);
          if (out.length >= maxRows) break;
        }
        if (out.length) return out;
      } catch (_) {}
    }
    if (typeof col === "object") {
      return Object.values(col).slice(0, maxRows);
    }
    return [];
  }

  async function drainEntriesIterator(iter, maxRows, predicate = null, maxScan = 50000) {
    if (!iter) return [];
    const rows = [];
    let scanned = 0;
    const scanCap = Math.max(maxRows, maxScan);
    const pushEntry = (entry) => {
      if (entry == null) return;
      const row = Array.isArray(entry) && entry.length >= 2 ? entry[1] : entry;
      if (predicate && !predicate(row)) return;
      rows.push(row);
    };
    if (typeof iter[Symbol.asyncIterator] === "function") {
      for await (const entry of iter) {
        scanned += 1;
        pushEntry(entry);
        if (rows.length >= maxRows || scanned >= scanCap) break;
      }
      return rows;
    }
    if (typeof iter[Symbol.iterator] === "function") {
      for (const entry of iter) {
        scanned += 1;
        pushEntry(entry);
        if (rows.length >= maxRows || scanned >= scanCap) break;
      }
      return rows;
    }
    if (typeof iter.next === "function") {
      while (rows.length < maxRows && scanned < scanCap) {
        const step = await iter.next();
        if (!step || step.done) break;
        scanned += 1;
        pushEntry(step.value);
      }
      return rows;
    }
    return rows;
  }

  async function readReStoreTable(reStore, tableName, maxRows = 4000) {
    if (!reStore) return [];

    // 1. Official ReStore API: runInTransaction(async (tx) => tx.table(name).entries(), "readonly")
    if (typeof reStore.runInTransaction === "function") {
      try {
        const txRows = await reStore.runInTransaction(async (tx) => {
          const tbl =
            (tx && typeof tx.table === "function" ? tx.table(tableName) : null) ||
            (tx && tx.tables && tx.tables[tableName]) ||
            (tx && tx[tableName]);
          if (!tbl || typeof tbl.entries !== "function") return [];
          const iter = await tbl.entries();
          return await drainEntriesIterator(iter, maxRows);
        }, "readonly");
        if (Array.isArray(txRows) && txRows.length > 0) return txRows;
      } catch (_) {}
    }

    // 2. Direct table.entries()
    const tables = reStore.tables || {};
    const tbl = tables[tableName] || (typeof reStore.table === "function" ? reStore.table(tableName) : null);
    if (tbl && typeof tbl.entries === "function") {
      try {
        const iter = await tbl.entries();
        const rows = await drainEntriesIterator(iter, maxRows);
        if (rows.length > 0) return rows;
      } catch (_) {}
    }

    return [];
  }

  function extractRowColumnTypes(row) {
    if (!row || typeof row !== "object") return [];
    return Object.keys(row).slice(0, 45).map((k) => {
      const v = row[k];
      if (v === null) return `${k}:null`;
      if (Array.isArray(v)) return `${k}:arr[${v.length}]`;
      return `${k}:${typeof v}`;
    });
  }

  function getCurrentUserId() {
    try {
      const m = (document.cookie || "").match(/(?:^|;\s*)c_user=(\d+)/);
      return m ? m[1] : null;
    } catch (_) {
      return null;
    }
  }

  // Meta's Lightspeed I64 values may be stored as { _tag: "i64", 0: high, 1: low }, [high, low], BigInt, number, or string.
  function extractI64Parts(val) {
    if (!val || typeof val !== "object") return null;
    if (Array.isArray(val) && val.length === 2 && typeof val[0] === "number" && typeof val[1] === "number") {
      return [val[0], val[1]];
    }
    if (typeof val[0] === "number" && typeof val[1] === "number") {
      return [val[0], val[1]];
    }
    return null;
  }

  function i64ToString(val) {
    if (val == null) return "";
    if (typeof val === "string") return val;
    if (typeof val === "bigint") return val.toString();
    if (typeof val === "number") return Number.isFinite(val) ? String(Math.trunc(val)) : "";
    const parts = extractI64Parts(val);
    if (parts) {
      try {
        const high = BigInt(parts[0]);
        const low = BigInt(parts[1] >>> 0);
        return ((high << 32n) | low).toString();
      } catch (_) {
        return String(parts[0]) + ":" + String(parts[1]);
      }
    }
    return String(val);
  }

  function i64ToNumber(val) {
    if (val == null) return null;
    if (typeof val === "number") return Number.isFinite(val) ? Math.trunc(val) : null;
    if (typeof val === "bigint") {
      const n = Number(val);
      return Number.isSafeInteger(n) ? n : null;
    }
    if (typeof val === "string" && /^-?\d+$/.test(val.trim())) {
      const n = Number(val.trim());
      return Number.isFinite(n) ? Math.trunc(n) : null;
    }
    const parts = extractI64Parts(val);
    if (parts) {
      const combined = parts[0] * 4294967296 + (parts[1] >>> 0);
      return Number.isFinite(combined) ? Math.trunc(combined) : null;
    }
    return null;
  }

  function pick(obj, keys, fallback = null) {
    if (!obj || typeof obj !== "object") return fallback;
    for (const k of keys) {
      if (obj[k] !== undefined && obj[k] !== null) return obj[k];
    }
    return fallback;
  }

  function pickNonEmptyString(obj, keys, fallback = null) {
    if (!obj || typeof obj !== "object") return fallback;
    for (const k of keys) {
      const v = obj[k];
      if (typeof v === "string" && v.trim().length > 0) return v.trim();
    }
    return fallback;
  }

  const blobDataUrlCache = new Map();
  async function resolveMediaURL(rawUrl) {
    if (typeof rawUrl !== "string" || !rawUrl) return null;
    const unvaulted = unvaultText(rawUrl).trim();
    if (!unvaulted || isVaultedString(unvaulted)) return null;
    if (unvaulted.startsWith("data:") || unvaulted.startsWith("http://") || unvaulted.startsWith("https://")) {
      return unvaulted;
    }
    if (unvaulted.startsWith("blob:")) {
      if (blobDataUrlCache.has(unvaulted)) return blobDataUrlCache.get(unvaulted);
      try {
        const resp = await fetch(unvaulted);
        if (!resp.ok) return null;
        const blob = await resp.blob();
        const dataUrl = await new Promise((resolve) => {
          const reader = new FileReader();
          reader.onloadend = () => resolve(typeof reader.result === "string" ? reader.result : null);
          reader.onerror = () => resolve(null);
          reader.readAsDataURL(blob);
        });
        if (dataUrl) {
          if (blobDataUrlCache.size > 150) {
            const firstKey = blobDataUrlCache.keys().next().value;
            blobDataUrlCache.delete(firstKey);
          }
          blobDataUrlCache.set(unvaulted, dataUrl);
        }
        return dataUrl;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  function resolveStoreMap(db) {
    if (!db || !db.objectStoreNames) return null;
    const names = Array.from(db.objectStoreNames);
    const nameSet = new Set(names);
    const map = {};
    for (const [role, candidates] of Object.entries(TARGET_STORES)) {
      const found = candidates.find((c) => nameSet.has(c));
      if (found) map[role] = found;
    }
    if (map.threads && map.messages) {
      return { map, names };
    }
    return null;
  }

  function attachDatabase(db) {
    if (!db) return false;
    const resolved = resolveStoreMap(db);
    if (!resolved) return false;
    capturedDB = db;
    capturedDBName = db.name || null;
    resolvedStores = resolved.map;
    try {
      db.addEventListener("close", () => {
        if (capturedDB === db) {
          capturedDB = null;
        }
      });
    } catch (_) {}
    notifyMutation("attach");
    return true;
  }

  function notifyMutation(storeName) {
    if (storeName) dirtyStores.add(storeName);
    if (mutationTimer) return;
    mutationTimer = setTimeout(() => {
      const changed = Array.from(dirtyStores);
      dirtyStores.clear();
      mutationTimer = null;
      for (const cb of mutationListeners) {
        try {
          cb(changed);
        } catch (_) {}
      }
    }, 45);
  }

  function installIndexedDBHooks() {
    try {
      if (typeof indexedDB !== "undefined" && indexedDB && !indexedDB.__mnHooked) {
        const origOpen = indexedDB.open.bind(indexedDB);
        indexedDB.open = function (...args) {
          const req = origOpen(...args);
          try {
            req.addEventListener("success", () => {
              try {
                if (req.result) attachDatabase(req.result);
              } catch (_) {}
            });
          } catch (_) {}
          return req;
        };
        indexedDB.__mnHooked = true;
      }

      if (typeof IDBObjectStore !== "undefined" && IDBObjectStore.prototype && !IDBObjectStore.prototype.__mnHooked) {
        for (const method of ["put", "add", "delete"]) {
          const orig = IDBObjectStore.prototype[method];
          if (typeof orig !== "function") continue;
          IDBObjectStore.prototype[method] = function (...args) {
            const storeName = this && this.name;
            if (
              storeName &&
              Object.values(resolvedStores).includes(storeName)
            ) {
              notifyMutation(storeName);
            }
            return orig.apply(this, args);
          };
        }
        IDBObjectStore.prototype.__mnHooked = true;
      }
    } catch (_) {}
  }

  async function discoverDatabase() {
    if (capturedDB) return capturedDB;
    if (discoveryInFlight) return discoveryInFlight;
    discoveryInFlight = (async () => {
      try {
        if (typeof indexedDB === "undefined" || typeof indexedDB.databases !== "function") {
          return null;
        }
        const dbs = await indexedDB.databases();
        const sorted = (dbs || [])
          .filter((d) => d && d.name)
          .sort((a, b) => {
            const score = (n) => (/restore|ls|msgr|messenger/i.test(n) ? 0 : 1);
            return score(a.name) - score(b.name);
          });
        for (const info of sorted) {
          const db = await new Promise((resolve) => {
            try {
              const req = indexedDB.open(info.name);
              req.onsuccess = () => resolve(req.result);
              req.onerror = () => resolve(null);
              req.onblocked = () => resolve(null);
            } catch (_) {
              resolve(null);
            }
          });
          if (!db) continue;
          if (attachDatabase(db)) {
            return db;
          }
          try { db.close(); } catch (_) {}
        }
      } catch (_) {}
      return null;
    })();
    try {
      return await discoveryInFlight;
    } finally {
      discoveryInFlight = null;
    }
  }

  function readAllFromStore(db, storeName, maxItems = 2500) {
    return new Promise((resolve) => {
      if (!db || !storeName) return resolve([]);
      try {
        const tx = db.transaction([storeName], "readonly");
        const store = tx.objectStore(storeName);
        if (typeof store.getAll === "function") {
          const req = store.getAll(null, maxItems);
          req.onsuccess = () => resolve(Array.isArray(req.result) ? req.result : []);
          req.onerror = () => resolve([]);
        } else {
          const out = [];
          const req = store.openCursor();
          req.onsuccess = (ev) => {
            const cursor = ev.target.result;
            if (!cursor || out.length >= maxItems) return resolve(out);
            out.push(cursor.value);
            cursor.continue();
          };
          req.onerror = () => resolve(out);
        }
      } catch (_) {
        resolve([]);
      }
    });
  }

  function countStore(db, storeName) {
    return new Promise((resolve) => {
      if (!db || !storeName) return resolve(0);
      try {
        const tx = db.transaction([storeName], "readonly");
        const req = tx.objectStore(storeName).count();
        req.onsuccess = () => resolve(typeof req.result === "number" ? req.result : 0);
        req.onerror = () => resolve(0);
      } catch (_) {
        resolve(0);
      }
    });
  }

  function readSampleKeys(db, storeName) {
    return new Promise((resolve) => {
      if (!db || !storeName) return resolve([]);
      try {
        const tx = db.transaction([storeName], "readonly");
        const req = tx.objectStore(storeName).openCursor();
        req.onsuccess = (ev) => {
          const cursor = ev.target.result;
          if (!cursor || !cursor.value || typeof cursor.value !== "object") return resolve([]);
          resolve(Object.keys(cursor.value).slice(0, 40));
        };
        req.onerror = () => resolve([]);
      } catch (_) {
        resolve([]);
      }
    });
  }

  function formatShortTime(tsMs) {
    if (!tsMs || tsMs <= 0) return "";
    try {
      const d = new Date(tsMs);
      const hh = String(d.getHours()).padStart(2, "0");
      const mm = String(d.getMinutes()).padStart(2, "0");
      return `${hh}:${mm}`;
    } catch (_) {
      return "";
    }
  }

  function formatRelativeThreadTime(tsMs) {
    if (!tsMs || tsMs <= 0) return "";
    const diffSec = Math.max(0, Math.floor((Date.now() - tsMs) / 1000));
    if (diffSec < 60) return "now";
    if (diffSec < 3600) return `${Math.floor(diffSec / 60)}m`;
    if (diffSec < 86400) return `${Math.floor(diffSec / 3600)}h`;
    if (diffSec < 604800) return `${Math.floor(diffSec / 86400)}d`;
    const d = new Date(tsMs);
    return `${d.getDate()}/${d.getMonth() + 1}`;
  }

  function normalizeFolder(rawFolder) {
    const f = String(rawFolder || "inbox").toLowerCase();
    if (f.includes("archive")) return "archive";
    if (f.includes("market")) return "marketplace";
    if (f.includes("pending") || f.includes("other") || f.includes("request")) return "requests";
    return "chats";
  }

  function isE2EEThreadRecord(rec, activeHref) {
    const threadType = i64ToNumber(pick(rec, ["threadType", "thread_type"]));
    // Meta Lightspeed E2EE thread types: 15 (1:1 E2EE), 16 (group E2EE), 201/202 (Armadillo)
    if (threadType === 15 || threadType === 16 || threadType === 201 || threadType === 202) return true;
    const mailboxType = i64ToNumber(pick(rec, ["mailboxType", "mailbox_type"]));
    if (mailboxType === 4096) return true;
    const syncGroup = i64ToNumber(pick(rec, ["syncGroup", "sync_group"]));
    if (syncGroup === 95) return true;
    if (pick(rec, ["isE2EE", "isArmadillo", "isSecure", "is_e2ee"]) === true) return true;
    if (activeHref && activeHref.includes("/e2ee/")) return true;
    return false;
  }

  function mapAttachmentKind(rawType, mimeType) {
    const mime = String(mimeType || "").toLowerCase();
    if (mime.startsWith("image/")) return "image";
    if (mime.startsWith("video/")) return "video";
    if (mime.startsWith("audio/")) return "audio";
    const t = i64ToNumber(rawType);
    // Lightspeed attachmentType enum: 2=image, 3=animated_image/gif, 4=video, 5=audio, 6=file, 7=xma/link, 1=sticker
    if (t === 1) return "sticker";
    if (t === 2 || t === 3) return "image";
    if (t === 4) return "video";
    if (t === 5) return "audio";
    if (t === 7) return "link";
    return "file";
  }

  function normalizeHttpUrl(raw) {
    if (typeof raw !== "string" || !raw.trim()) return null;
    const u = unvaultText(raw).trim();
    if (!u || isVaultedString(u)) return null;
    if (u.startsWith("https://") || u.startsWith("http://") || u.startsWith("data:") || u.startsWith("blob:")) {
      return u;
    }
    return null;
  }

  function normalizeRelativeFallbackUrl(raw) {
    if (typeof raw !== "string" || !raw.trim()) return null;
    const u = unvaultText(raw).trim();
    if (!u || isVaultedString(u)) return null;
    if (u.startsWith("https://") || u.startsWith("http://")) return u;
    if (u.startsWith("/")) return "https://www.messenger.com" + u;
    return null;
  }

  function buildContactIndex(contacts) {
    const map = new Map();
    const byName = new Map();
    for (const c of contacts) {
      const id = i64ToString(pick(c, ["id", "contactId", "contact_id", "fbid"]));
      if (!id) continue;
      const rawName = pickNonEmptyString(c, ["name", "fullName", "full_name", "shortName", "short_name"], "") || "";
      const name = unvaultText(rawName);
      const avatarURL =
        normalizeHttpUrl(pickNonEmptyString(c, ["profilePictureUrl", "profilePictureLargeUrl", "profile_picture_url", "avatarUrl", "avatar_url"], null)) ||
        normalizeRelativeFallbackUrl(pickNonEmptyString(c, ["profilePictureFallbackUrl"], null));
      const entry = {
        id,
        name,
        avatarURL,
        username: pickNonEmptyString(c, ["username"], null)
      };
      map.set(id, entry);
      if (name && entry.avatarURL && !byName.has(name.toLowerCase())) {
        byName.set(name.toLowerCase(), entry);
      }
    }
    map._byName = byName;
    return map;
  }

  const VAULT_TOKEN_RE = /(\d{6,}##\d{6,})([A-Za-z0-9+/=_-]+)\1/g;
  const VAULT_DETECT_RE = /\d{6,}##\d{6,}/;
  let cachedUnvaultFn = null;
  let cachedVaultModuleName = null;

  function isVaultedString(str) {
    return typeof str === "string" && VAULT_DETECT_RE.test(str);
  }

  function extractUnvaultMethod(mod) {
    if (!mod) return null;
    if (typeof mod === "function") return mod;
    if (typeof mod !== "object") return null;
    const methodNames = [
      "unvault",
      "unvaultString",
      "unvaultOrThrow",
      "unvaultWithoutLogging",
      "unvaultForUI",
      "unvaultNullable"
    ];
    for (const m of methodNames) {
      if (typeof mod[m] === "function") return mod[m].bind(mod);
    }
    if (mod.default && typeof mod.default === "object") {
      for (const m of methodNames) {
        if (typeof mod.default[m] === "function") return mod.default[m].bind(mod.default);
      }
    }
    return null;
  }

  function discoverUnvaulter() {
    if (cachedUnvaultFn) return cachedUnvaultFn;
    if (typeof window === "undefined" || typeof window.require !== "function") return null;

    const moduleCandidates = [
      "MAWVault",
      "MAWVaulting",
      "MAWVaultingUtils",
      "MAWVaultUtils",
      "MWVault",
      "MAWStringVault",
      "MAWVaultImpl"
    ];

    // Also probe Meta's internal module registry if available
    try {
      const dbg = window.require("__debug");
      if (dbg && dbg.modulesMap && typeof dbg.modulesMap === "object") {
        for (const name of Object.keys(dbg.modulesMap)) {
          if (/MAWVault|Vault/i.test(name) && !moduleCandidates.includes(name)) {
            moduleCandidates.push(name);
          }
        }
      }
    } catch (_) {}

    for (const name of moduleCandidates) {
      try {
        const mod = window.require(name);
        const fn = extractUnvaultMethod(mod);
        if (fn) {
          cachedUnvaultFn = fn;
          cachedVaultModuleName = name;
          return fn;
        }
      } catch (_) {}
    }
    return null;
  }

  function unvaultText(str) {
    if (typeof str !== "string" || !str) return "";
    if (!isVaultedString(str)) return str;
    const fn = discoverUnvaulter();
    if (!fn) return str;
    try {
      const decoded = fn(str);
      if (typeof decoded === "string" && !isVaultedString(decoded)) {
        return decoded;
      }
    } catch (_) {}
    try {
      return str.replace(VAULT_TOKEN_RE, (full) => {
        try {
          const dec = fn(full);
          return typeof dec === "string" && !isVaultedString(dec) ? dec : full;
        } catch (_) {
          return full;
        }
      });
    } catch (_) {
      return str;
    }
  }

  function resolveTemplates(str, contacts, currentUserId) {
    if (typeof str !== "string" || !str || !str.includes("$")) return str || "";
    return str.replace(/\$(?:PARTICIPANT|CONTACT)_(FIRST_NAME|NAME)\((\d+)\)/g, (_, kind, uid) => {
      if (currentUserId && uid === String(currentUserId)) {
        return "You";
      }
      const contact = contacts && contacts.get(uid);
      const fullName = contact && contact.name ? contact.name.trim() : "";
      if (!fullName) return "Someone";
      if (kind === "FIRST_NAME") {
        const parts = fullName.split(/\s+/);
        return parts[parts.length - 1] || fullName;
      }
      return fullName;
    });
  }

  function decodeDisplayText(raw, contacts, currentUserId) {
    const str = String(raw == null ? "" : raw);
    if (!str) return "";
    return resolveTemplates(unvaultText(str), contacts, currentUserId);
  }

  async function probeSchema() {
    const reStore = discoverReStoreFromReactFiber();
    if (reStore) {
      const tables = reStore.tables || {};
      const storeNames = Object.keys(tables).sort();
      const [threads, messages, contacts, reactions, reactionsV2, attachments, participants] = await Promise.all([
        readReStoreTable(reStore, "threads", 2000),
        readReStoreTable(reStore, "messages", 5000),
        readReStoreTable(reStore, "contacts", 3000),
        readReStoreTable(reStore, "reactions", 3000),
        readReStoreTable(reStore, "reactions_v2", 3000),
        readReStoreTable(reStore, "attachments", 3000),
        readReStoreTable(reStore, "participants", 3000)
      ]);
      const unvaulter = discoverUnvaulter();
      let unvaultTested = "none";
      const sampleVaulted = messages.find((m) => isVaultedString(m && m.text)) || threads.find((t) => isVaultedString(t && t.snippet));
      if (sampleVaulted) {
        const raw = sampleVaulted.text || sampleVaulted.snippet;
        const dec = unvaultText(raw);
        unvaultTested = !isVaultedString(dec) && dec.length > 0 ? "ok" : "failed";
      }
      const router = discoverCometRouter();
      const schemaSample = {
        _vaultStatus: [cachedVaultModuleName || "not_found", unvaulter ? "ready" : "missing", "test:" + unvaultTested],
        _routerStatus: [router ? "CometRouter" : "not_found", router ? "ready" : "missing"],
        threads: threads.length ? extractRowColumnTypes(threads[0]) : [],
        messages: messages.length ? extractRowColumnTypes(messages[messages.length - 1]) : [],
        contacts: contacts.length ? extractRowColumnTypes(contacts[0]) : [],
        reactions: reactions.length ? extractRowColumnTypes(reactions[0]) : [],
        reactions_v2: reactionsV2.length ? extractRowColumnTypes(reactionsV2[0]) : [],
        attachments: attachments.length ? extractRowColumnTypes(attachments[0]) : [],
        participants: participants.length ? extractRowColumnTypes(participants[0]) : []
      };
      if (!threads.length && !messages.length) {
        try {
          const iter = reStore.tables.threads.entries();
          schemaSample._iterKeys = iter && typeof iter === "object"
            ? Array.from(new Set([...Object.keys(iter), ...Object.getOwnPropertyNames(Object.getPrototypeOf(iter) || {})])).slice(0, 25)
            : [typeof iter];
        } catch (e) {
          schemaSample._iterErr = [String(e && e.message || e)];
        }
      }
      return {
        isAvailable: true,
        databaseName: "ReStore(InMemory)",
        storeNames,
        threadCount: threads.length,
        messageCount: messages.length,
        contactCount: contacts.length,
        reactionCount: reactions.length + reactionsV2.length,
        attachmentCount: attachments.length,
        schemaSample
      };
    }

    const db = await discoverDatabase();
    if (!db) {
      let idbNames = [];
      try {
        if (typeof indexedDB !== "undefined" && typeof indexedDB.databases === "function") {
          const allDbs = await indexedDB.databases();
          idbNames = (allDbs || []).map((d) => d.name).filter(Boolean).slice(0, 30);
        }
      } catch (_) {}
      return {
        isAvailable: false,
        databaseName: null,
        storeNames: idbNames,
        threadCount: 0,
        messageCount: 0,
        contactCount: 0,
        reactionCount: 0,
        attachmentCount: 0,
        schemaSample: {
          _hasRequire: [typeof window.require === "function" ? "yes" : "no"],
          _idbCount: [String(idbNames.length)]
        }
      };
    }
    const storeNames = Array.from(db.objectStoreNames || []);
    const [threadCount, messageCount, contactCount, reactionCount, attachmentCount] = await Promise.all([
      countStore(db, resolvedStores.threads),
      countStore(db, resolvedStores.messages),
      countStore(db, resolvedStores.contacts),
      countStore(db, resolvedStores.reactions),
      countStore(db, resolvedStores.attachments)
    ]);
    const schemaSample = {};
    for (const [role, name] of Object.entries(resolvedStores)) {
      schemaSample[role] = await readSampleKeys(db, name);
    }
    return {
      isAvailable: true,
      databaseName: capturedDBName,
      storeNames,
      threadCount,
      messageCount,
      contactCount,
      reactionCount,
      attachmentCount,
      schemaSample
    };
  }

  async function readTable(role, maxItems = 2500) {
    const reStore = discoverReStoreFromReactFiber();
    if (reStore) {
      if (role === "reactions") {
        const [r1, r2] = await Promise.all([
          readReStoreTable(reStore, "reactions", maxItems),
          readReStoreTable(reStore, "reactions_v2", maxItems)
        ]);
        return r1.length >= r2.length ? r1 : r2;
      }
      const candidates = TARGET_STORES[role] || [role];
      for (const name of candidates) {
        const rows = await readReStoreTable(reStore, name, maxItems);
        if (rows.length > 0) return rows;
      }
      return [];
    }
    const db = await discoverDatabase();
    if (!db || !resolvedStores[role]) return [];
    return await readAllFromStore(db, resolvedStores[role], maxItems);
  }

  async function readTablesInSingleTx(tableLimits) {
    const reStore = discoverReStoreFromReactFiber();
    const out = {};
    for (const name of Object.keys(tableLimits)) out[name] = [];
    const normalizeSpec = (spec) =>
      typeof spec === "number"
        ? { maxRows: spec, filter: null, maxScan: Math.max(spec, 50000) }
        : {
            maxRows: spec.maxRows || 4000,
            filter: typeof spec.filter === "function" ? spec.filter : null,
            maxScan: spec.maxScan || Math.max(spec.maxRows || 4000, 50000)
          };
    if (reStore && typeof reStore.runInTransaction === "function") {
      try {
        await reStore.runInTransaction(async (tx) => {
          for (const [name, rawSpec] of Object.entries(tableLimits)) {
            const spec = normalizeSpec(rawSpec);
            const tbl =
              (tx && typeof tx.table === "function" ? tx.table(name) : null) ||
              (tx && tx.tables && tx.tables[name]) ||
              (tx && tx[name]);
            if (!tbl || typeof tbl.entries !== "function") continue;
            try {
              const iter = await tbl.entries();
              out[name] = await drainEntriesIterator(iter, spec.maxRows, spec.filter, spec.maxScan);
            } catch (_) {}
          }
        }, "readonly");
        return out;
      } catch (_) {}
    }
    await Promise.all(
      Object.entries(tableLimits).map(async ([name, rawSpec]) => {
        const spec = normalizeSpec(rawSpec);
        const rows = await readTable(name, spec.maxScan);
        out[name] = spec.filter ? rows.filter(spec.filter).slice(0, spec.maxRows) : rows.slice(0, spec.maxRows);
      })
    );
    return out;
  }

  async function getContactsIndex(rawContactsOverride = null) {
    const now = Date.now();
    if (!rawContactsOverride && cachedContactsIndex && now - cachedContactsAt < 60000) {
      return cachedContactsIndex;
    }
    const rawContacts = rawContactsOverride || (await readTable("contacts", 3000));
    cachedContactsIndex = buildContactIndex(rawContacts);
    cachedContactsAt = now;
    return cachedContactsIndex;
  }

  async function queryThreads(folder = "chats", limit = 60) {
    const needsContacts = !cachedContactsIndex || Date.now() - cachedContactsAt >= 60000;
    const batchSpec = { threads: 1500, participants: 4000 };
    if (needsContacts) batchSpec.contacts = 3000;
    const batch = await readTablesInSingleTx(batchSpec);
    const rawThreads = batch.threads || [];
    const rawParticipants = batch.participants || [];
    if (!rawThreads.length) return null;

    const contacts = await getContactsIndex(needsContacts ? batch.contacts : null);
    const participantsByThread = new Map();
    for (const p of rawParticipants) {
      const tk = i64ToString(pick(p, ["threadKey", "thread_key"]));
      const cid = i64ToString(pick(p, ["contactId", "contact_id", "userId", "user_id"]));
      if (!tk || !cid) continue;
      if (!participantsByThread.has(tk)) participantsByThread.set(tk, []);
      participantsByThread.get(tk).push(cid);
    }

    const activeThreadID = typeof extractThreadId === "function" ? extractThreadId(location.pathname || "") : null;
    const currentUserId = getCurrentUserId();
    const nowMs = Date.now();
    const items = [];

    for (const t of rawThreads) {
      const id = i64ToString(pick(t, ["threadKey", "thread_key", "id"]));
      if (!id) continue;
      const cfbid = i64ToString(pick(t, ["consistentThreadFbid", "consistent_thread_fbid"]));
      if (cfbid) threadKeyByFbid.set(cfbid, id);
      const mappedFolder = normalizeFolder(pick(t, ["folderName", "folder_name", "folder"], "inbox"));
      if (folder && mappedFolder !== folder) continue;

      const lastActivityMs = i64ToNumber(pick(t, ["lastActivityTimestampMs", "last_activity_timestamp_ms", "updatedTimestampMs"]));
      const lastReadMs = i64ToNumber(pick(t, ["lastReadWatermarkTimestampMs", "last_read_watermark_timestamp_ms"]));
      const muteExpireMs = i64ToNumber(pick(t, ["muteExpireTimeMs", "mute_expire_time_ms"]));
      const participantIDs = participantsByThread.get(id) || [];
      const consistentFbid = i64ToString(pick(t, ["consistentThreadFbid", "consistent_thread_fbid"]));
      const snippetSenderId = i64ToString(pick(t, ["snippetSenderContactId", "snippet_sender_contact_id"]));
      const peerId =
        participantIDs.find((pid) => pid !== currentUserId) ||
        (snippetSenderId && snippetSenderId !== currentUserId ? snippetSenderId : null) ||
        consistentFbid ||
        id;
      const peerContact =
        contacts.get(peerId) ||
        contacts.get(consistentFbid) ||
        contacts.get(id);

      const rawTitle =
        pickNonEmptyString(t, ["threadName", "thread_name", "name"], "") ||
        peerContact?.name ||
        "Conversation";
      const title = decodeDisplayText(rawTitle, contacts, currentUserId) || "Conversation";
      const directThreadPic = normalizeHttpUrl(pickNonEmptyString(t, [
        "threadPictureUrl",
        "thread_picture_url",
        "imageUri"
      ], null));
      const fallbackThreadPic = normalizeRelativeFallbackUrl(pickNonEmptyString(t, [
        "threadPictureUrlFallback"
      ], null));
      const nameContact = title && contacts._byName ? contacts._byName.get(title.toLowerCase()) : null;
      const avatarURL = directThreadPic || peerContact?.avatarURL || nameContact?.avatarURL || fallbackThreadPic || null;
      const snippet = decodeDisplayText(pick(t, ["snippet", "lastMessageSnippet", "snippetText"], ""), contacts, currentUserId);
      const isE2EE = isE2EEThreadRecord(t, activeThreadID === id ? location.pathname : "");
      const href = isE2EE ? `/e2ee/t/${id}/` : `/t/${id}/`;
      const explicitUnread = i64ToNumber(pick(t, ["unreadCount", "unread_count"]));
      const isUnread =
        (explicitUnread != null && explicitUnread > 0) ||
        (lastActivityMs != null && lastReadMs != null && lastActivityMs > lastReadMs);
      const isMuted = muteExpireMs != null && (muteExpireMs === -1 || muteExpireMs > nowMs);

      items.push({
        id,
        href,
        title,
        snippet,
        timestampText: formatRelativeThreadTime(lastActivityMs),
        avatarURL,
        isUnread,
        isActive: activeThreadID === id,
        isE2EE,
        isMuted,
        lastActivityTimestampMs: lastActivityMs,
        unreadCount: explicitUnread != null ? explicitUnread : (isUnread ? 1 : 0),
        muteExpireTimeMs: muteExpireMs,
        participantIDs,
        folder: mappedFolder,
        dataSource: "lightspeed"
      });
    }

    items.sort((a, b) => (b.lastActivityTimestampMs || 0) - (a.lastActivityTimestampMs || 0));
    return items.slice(0, limit);
  }

  async function queryMessages(threadID, options = {}) {
    if (!threadID) return null;

    const limit = options.limit || 80;
    const beforeTimestampMs = options.beforeTimestampMs || null;
    const currentUserId = getCurrentUserId();

    const needsContacts = !cachedContactsIndex || Date.now() - cachedContactsAt >= 60000;
    const threadIDStr = String(threadID);

    // Resolve URL threadID -> canonicalThreadKey first so we can stream-filter ReStore tables
    // without truncating older messages/attachments behind a global row cap.
    let canonicalThreadKey = threadKeyByFbid.get(threadIDStr) || threadIDStr;
    if (!threadKeyByFbid.has(threadIDStr)) {
      const rawThreads = await readTable("threads", 2000);
      const matchedThread = rawThreads.find((t) => {
        const tk = i64ToString(pick(t, ["threadKey", "thread_key"]));
        const cfbid = i64ToString(pick(t, ["consistentThreadFbid", "consistent_thread_fbid"]));
        if (cfbid && tk) threadKeyByFbid.set(cfbid, tk);
        if (tk) threadKeyByFbid.set(tk, tk);
        return tk === canonicalThreadKey || (cfbid && cfbid === canonicalThreadKey);
      });
      if (matchedThread) {
        const resolvedKey = i64ToString(pick(matchedThread, ["threadKey", "thread_key"]));
        if (resolvedKey) canonicalThreadKey = resolvedKey;
      }
    }

    const matchesThread = (row) => {
      const tk = i64ToString(pick(row, ["threadKey", "thread_key"]));
      return tk === canonicalThreadKey || tk === threadIDStr;
    };
    const matchesThreadIfPresent = (row) => {
      const rawTk = pick(row, ["threadKey", "thread_key"]);
      if (rawTk == null) return true;
      const tk = i64ToString(rawTk);
      return tk === canonicalThreadKey || tk === threadIDStr;
    };

    const batchSpec = {
      messages: { maxRows: Math.max(limit + 200, 10000), filter: matchesThread, maxScan: 80000 },
      reactions: { maxRows: 10000, filter: matchesThreadIfPresent, maxScan: 50000 },
      reactions_v2: { maxRows: 10000, filter: matchesThreadIfPresent, maxScan: 50000 },
      attachments: { maxRows: 10000, filter: matchesThread, maxScan: 50000 },
      participants: { maxRows: 500, filter: matchesThread, maxScan: 20000 }
    };
    if (needsContacts) batchSpec.contacts = 5000;

    const batch = await readTablesInSingleTx(batchSpec);
    const rawMessages = batch.messages || [];
    const rawReactions = (batch.reactions && batch.reactions.length >= (batch.reactions_v2 ? batch.reactions_v2.length : 0))
      ? batch.reactions
      : (batch.reactions_v2 || []);
    const rawAttachments = batch.attachments || [];
    const rawParticipants = batch.participants || [];
    const contacts = await getContactsIndex(needsContacts ? batch.contacts : null);

    const threadMsgs = rawMessages.filter((m) => {
      if (pick(m, ["isUnsent", "is_unsent", "isExpired", "is_expired"]) === true) return false;
      if (beforeTimestampMs != null) {
        const ts = i64ToNumber(pick(m, ["timestampMs", "timestamp_ms"]));
        if (ts != null && ts >= beforeTimestampMs) return false;
      }
      return true;
    });
    if (!threadMsgs.length) return null;

    const dedupedByOtid = new Map();
    const withoutOtid = [];
    for (const row of threadMsgs) {
      const otid = i64ToString(pick(row, ["offlineThreadingId", "offline_threading_id"]));
      if (!otid) {
        withoutOtid.push(row);
        continue;
      }
      const existing = dedupedByOtid.get(otid);
      if (!existing) {
        dedupedByOtid.set(otid, row);
      } else {
        const existingSendStatus = i64ToNumber(pick(existing, ["sendStatusV2", "sendStatus", "send_status"]));
        const currentSendStatus = i64ToNumber(pick(row, ["sendStatusV2", "sendStatus", "send_status"]));
        if (existingSendStatus === 1 && currentSendStatus !== 1) {
          dedupedByOtid.set(otid, row);
        }
      }
    }
    const mergedThreadMsgs = [...withoutOtid, ...dedupedByOtid.values()];
    mergedThreadMsgs.sort((a, b) => {
      const ta = i64ToNumber(pick(a, ["timestampMs", "timestamp_ms"])) || 0;
      const tb = i64ToNumber(pick(b, ["timestampMs", "timestamp_ms"])) || 0;
      if (ta !== tb) return ta - tb;
      const sa = i64ToNumber(pick(a, ["primarySortKey", "primary_sort_key"])) || 0;
      const sb = i64ToNumber(pick(b, ["primarySortKey", "primary_sort_key"])) || 0;
      return sa - sb;
    });

    const sliced = mergedThreadMsgs.slice(-limit);
    const msgIdSet = new Set(sliced.map((m) => i64ToString(pick(m, ["messageId", "message_id", "id"]))));

    const reactionsByMsg = new Map();
    for (const r of rawReactions) {
      const mid = i64ToString(pick(r, ["messageId", "message_id"]));
      if (!msgIdSet.has(mid)) continue;
      const emoji = String(pick(r, ["reaction", "emoji"], "") || "");
      const actorId = i64ToString(pick(r, ["actorId", "actor_id"]));
      if (!emoji) continue;
      if (!reactionsByMsg.has(mid)) reactionsByMsg.set(mid, new Map());
      const emojiMap = reactionsByMsg.get(mid);
      if (!emojiMap.has(emoji)) emojiMap.set(emoji, []);
      if (actorId && !emojiMap.get(emoji).includes(actorId)) {
        emojiMap.get(emoji).push(actorId);
      }
    }

    const attachmentsByMsg = new Map();
    for (const a of rawAttachments) {
      const mid = i64ToString(pick(a, ["messageId", "message_id"]));
      if (!msgIdSet.has(mid)) continue;
      const rawUrl = pickNonEmptyString(a, ["previewUrl", "previewUrlFallback", "preview_url", "playableUrl", "playable_url", "actionUrl", "action_url", "defaultCtaUrl"], "");
      const url = await resolveMediaURL(rawUrl);
      if (!url) continue;
      const mimeType = pickNonEmptyString(a, ["previewUrlMimeType", "mimeType", "mime_type"], null);
      const w = i64ToNumber(pick(a, ["previewWidth", "preview_width", "originalWidth"]));
      const h = i64ToNumber(pick(a, ["previewHeight", "preview_height", "originalHeight"]));
      const rawTitle = pickNonEmptyString(a, ["titleText", "title_text", "subtitleText", "filename"], null);
      const rawPlayable = pickNonEmptyString(a, ["playableUrl", "playable_url"], null);
      const playableURL = rawPlayable ? await resolveMediaURL(rawPlayable) : null;
      if (!attachmentsByMsg.has(mid)) attachmentsByMsg.set(mid, []);
      attachmentsByMsg.get(mid).push({
        id: i64ToString(pick(a, ["attachmentFbid", "attachment_fbid", "id"])) || ("att_" + attachmentsByMsg.get(mid).length),
        kind: mapAttachmentKind(pick(a, ["attachmentType", "attachment_type"]), mimeType),
        url,
        aspectRatio: w && h && h > 0 ? w / h : null,
        title: rawTitle ? decodeDisplayText(rawTitle, contacts, currentUserId) : null,
        mimeType,
        fileSize: i64ToNumber(pick(a, ["filesize", "fileSize", "file_size"])),
        durationMs: i64ToNumber(pick(a, ["playableDurationMs", "playable_duration_ms"])),
        playableURL
      });
    }

    const threadParticipants = rawParticipants.filter((p) => {
      const tk = i64ToString(pick(p, ["threadKey", "thread_key"]));
      return tk === canonicalThreadKey || tk === String(threadID);
    });

    // Place each participant's read receipt on the latest message they have read (1-on-1 & group).
    const receiptsByMsgIndex = new Map();
    let maxDeliveredWatermark = null;
    for (const p of threadParticipants) {
      const pid = i64ToString(pick(p, ["contactId", "contact_id", "userId", "user_id"]));
      if (!pid || pid === currentUserId) continue;

      const dwm = i64ToNumber(pick(p, ["deliveredWatermarkTimestampMs", "delivered_watermark_timestamp_ms"]));
      if (dwm != null && dwm > 0 && (maxDeliveredWatermark == null || dwm > maxDeliveredWatermark)) {
        maxDeliveredWatermark = dwm;
      }

      const wm = i64ToNumber(pick(p, ["readWatermarkTimestampMs", "read_watermark_timestamp_ms"]));
      if (wm == null || wm <= 0) continue;

      let bestIdx = -1;
      for (let j = sliced.length - 1; j >= 0; j--) {
        const ts = i64ToNumber(pick(sliced[j], ["timestampMs", "timestamp_ms"]));
        if (ts != null && wm >= ts) {
          bestIdx = j;
          break;
        }
      }
      if (bestIdx >= 0) {
        const bestSenderId = i64ToString(pick(sliced[bestIdx], ["senderId", "sender_id"]));
        // Do not render a participant's own "seen" avatar underneath their own message.
        if (bestSenderId && bestSenderId === pid) continue;
        const contact = contacts.get(pid);
        if (!receiptsByMsgIndex.has(bestIdx)) receiptsByMsgIndex.set(bestIdx, []);
        receiptsByMsgIndex.get(bestIdx).push({
          userID: pid,
          name: contact?.name || null,
          readTimestampMs: wm,
          avatarURL: contact?.avatarURL || null
        });
      }
    }

    const messages = sliced.map((m, idx) => {
      const id = i64ToString(pick(m, ["messageId", "message_id", "id"])) || `ls_${idx}`;
      const senderID = i64ToString(pick(m, ["senderId", "sender_id"])) || null;
      const isOutgoing = Boolean(currentUserId && senderID && senderID === currentUserId);
      const senderContact = senderID ? contacts.get(senderID) : null;
      const timestampMs = i64ToNumber(pick(m, ["timestampMs", "timestamp_ms"]));
      const text = decodeDisplayText(pick(m, ["text", "body", "snippet"], ""), contacts, currentUserId);

      const replySourceId = i64ToString(pick(m, ["replySourceId", "reply_source_id"])) || null;
      const replySnippet = pick(m, ["replySnippet", "reply_snippet", "replyMessageText", "reply_message_text"], null);
      const replySenderId = i64ToString(pick(m, ["replySenderId", "reply_sender_id"])) || null;
      const replyTo = replySourceId || replySnippet ? {
        senderName: (replySenderId && contacts.get(replySenderId)?.name) || "Replied message",
        targetID: replySourceId,
        snippet: decodeDisplayText(replySnippet || "", contacts, currentUserId)
      } : null;

      const emojiMap = reactionsByMsg.get(id);
      const reactions = emojiMap
        ? Array.from(emojiMap.entries()).map(([emoji, actorIDs]) => ({
            emoji,
            count: Math.max(1, actorIDs.length),
            actorIDs
          }))
        : [];

      const readReceipts = receiptsByMsgIndex.get(idx) || [];
      const seenByAvatars = readReceipts
        .map((r) => r.avatarURL)
        .filter((url) => typeof url === "string" && url.length > 0);

      const sendStatus = i64ToNumber(pick(m, ["sendStatusV2", "sendStatus", "send_status"]));
      const isLatestMessage = idx === sliced.length - 1;
      const isDelivered = maxDeliveredWatermark != null && timestampMs != null && maxDeliveredWatermark >= timestampMs;
      let deliveryStatus = null;
      if (isOutgoing) {
        if (sendStatus === 1) {
          deliveryStatus = "Sending";
        } else if (isLatestMessage) {
          if (readReceipts.length > 0) {
            // Small read-receipt avatars replace the redundant "Seen" text on the latest message.
            deliveryStatus = null;
          } else if (isDelivered) {
            deliveryStatus = "Delivered";
          } else {
            deliveryStatus = "Sent";
          }
        }
      }

      return {
        id,
        domIndex: idx,
        senderName: isOutgoing ? "You" : (senderContact?.name || ""),
        senderID,
        senderAvatarURL: senderContact?.avatarURL || null,
        isOutgoing,
        text,
        timestampText: formatShortTime(timestampMs),
        timestampMs,
        offlineThreadingID: i64ToString(pick(m, ["offlineThreadingId", "offline_threading_id"])) || null,
        sectionTimestamp: null,
        attachments: attachmentsByMsg.get(id) || [],
        reactions,
        replyTo,
        deliveryStatus,
        seenByAvatars,
        readReceipts,
        dataSource: "lightspeed",
        isOptimistic: false
      };
    });

    return {
      messages,
      hasMore: threadMsgs.length > sliced.length
    };
  }

  async function queryReactionDetails(threadID, messageID) {
    if (!messageID) return null;

    const [rawReactions, rawContacts] = await Promise.all([
      readTable("reactions", 3000),
      readTable("contacts", 3000)
    ]);
    const currentUserId = getCurrentUserId();
    const contacts = buildContactIndex(rawContacts);

    const matching = rawReactions.filter(
      (r) => i64ToString(pick(r, ["messageId", "message_id"])) === String(messageID)
    );
    if (!matching.length) return null;

    return matching.map((r, idx) => {
      const actorId = i64ToString(pick(r, ["actorId", "actor_id"]));
      const contact = contacts.get(actorId);
      const isSelf = Boolean(currentUserId && actorId === currentUserId);
      return {
        id: `${messageID}_${actorId}_${idx}`,
        reactorName: isSelf ? "You" : (contact?.name || actorId || "Unknown"),
        avatarURL: contact?.avatarURL || null,
        emoji: String(pick(r, ["reaction", "emoji"], "") || ""),
        subtitle: isSelf ? "Click to remove" : (contact?.username || null),
        profileHref: actorId ? `https://www.facebook.com/${actorId}` : null,
        canRemove: isSelf
      };
    });
  }

  installIndexedDBHooks();

  return {
    isReady: () => Boolean(discoverReStoreFromReactFiber() || (capturedDB && resolvedStores.threads && resolvedStores.messages)),
    isVaultedString,
    unvaultText,
    resolveTemplates,
    resolveMediaURL,
    navigateSPA,
    discoverCometRouter,
    discoverDatabase,
    probeSchema,
    queryThreads,
    queryMessages,
    queryReactionDetails,
    subscribe(cb) {
      if (typeof cb === "function") mutationListeners.add(cb);
      return () => mutationListeners.delete(cb);
    }
  };
})();
