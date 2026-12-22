"use strict";

// ======================= 状態 =======================
var SHORTS_CLIP = 60;          // ショート1本の長さ（秒）— iOS/Android版と同じ
var SHORT_MAX_DURATION = 60;   // 「ショート棚」に載せる動画の最大長
var ALL_MEDIA_TTL = 60000;     // 全件リストのキャッシュ寿命（ミリ秒）
var FEED_CHUNK = 12;
var SHELF_SIZE = 15;           // 棚1枚に並べるショートの本数
var CHAPTER_COUNT = 10;        // 再生画面の下に出す「10等分」サムネの枚数
var CHAPTER_MIN_DURATION = 20; // これより短い動画では出さない（秒）

/**
 * サーバーが返す動画・写真 1 件(MediaServerKit の RemoteVideoInfo)。日時は ISO 8601 の文字列。
 * 旧サーバーが送らない項目は省略されうる。
 * @typedef {Object} MediaItem
 * @property {string} id
 * @property {string} filename
 * @property {number} duration
 * @property {string} importDate
 * @property {string | null} [creationDate]
 * @property {string | null} [mediaType]
 * @property {string | null} [parentAlbumID]
 * @property {number | null} [fileSize]
 * @property {string | null} [modificationDate]
 * @property {string | null} [accessDate]
 */
/**
 * サーバーが返すアルバム 1 件(MediaServerKit の RemoteAlbumInfo)。
 * @typedef {Object} AlbumInfo
 * @property {string} id
 * @property {string} name
 * @property {number} videoCount
 * @property {string | null} [type]
 * @property {string | null} [coverVideoID]
 */
/** @typedef {{ t: number, at: number }} ProgressMark */
/** @typedef {{ on: boolean, at: number }} FavoriteMark */
/** @typedef {{ on: boolean, t: number, at: number }} ShortsFavoriteMark */
/** @typedef {{ id: string, at: number }} HistoryEntry */
/** サーバー(GET /sync)から来る JSON。形は主張であって検証済みではないので，使う側で || 0 などの防御を残す。 */
/** @typedef {{ progress?: Object<string, { t?: number, at?: number } | null>, favorites?: Object<string, { on?: boolean, at?: number } | null>, shortsFavs?: Object<string, { on?: boolean, t?: number, at?: number } | null>, historyRemoved?: Object<string, number>, history?: Array<{ id?: string, at?: number } | null> }} SyncDocWire */
/** Mac の再生状態(GET /remote/playback)。これも検証前の形。 */
/** @typedef {{ isAvailable?: boolean, videoID?: unknown, duration?: unknown, currentTime?: unknown, isPlaying?: boolean, isMuted?: boolean, title?: unknown, canPlayPrevious?: boolean, canPlayNext?: boolean, volume?: unknown }} RemoteSnapshotWire */
/** 手元の端末との連携の状態(GET /remote/companion/state)。これも検証前の形。 */
/** @typedef {{ isAvailable?: boolean, videoID?: unknown, mediaTime?: unknown, duration?: unknown, isPlaying?: boolean, rate?: unknown, isMuted?: boolean, abLoopStart?: unknown, abLoopEnd?: unknown, isSubtitleOverlayHidden?: boolean, listenerCount?: unknown, serverTime?: unknown }} CompanionStateWire */
/** 手元に出す字幕 1 行(GET /remote/companion/subtitles の cues の要素)。 */
/** @typedef {{ index?: unknown, start?: unknown, end?: unknown, primary?: unknown, secondary?: unknown, loopStart?: unknown, loopEnd?: unknown }} CompanionCueWire */
/** @typedef {{ start: number, end: number, primary: string, secondary: string, loopStart: number, loopEnd: number }} CompanionCue */
/** @typedef {{ id: string, t: number, at: number }} ShortsFavoriteEntry */
/** @typedef {{ autoplay: boolean, repeat: string, shuffle: boolean, rate: number, volume: number, muted: boolean }} PlaybackSettings */

/**
 * 画面の状態。
 * @typedef {Object} AppState
 * @property {string} tab
 * @property {AlbumInfo[]} albums
 * @property {MediaItem[]} allVideos
 * @property {number} allVideosAt
 * @property {MediaItem[]} allPhotos
 * @property {number} allPhotosAt
 * @property {MediaItem[]} trash
 * @property {number} trashAt
 * @property {MediaItem[]} homeAll
 * @property {MediaItem[]} homeFiltered
 * @property {number} homeRendered
 * @property {MediaItem[]} shortsDeck
 * @property {Object<number, boolean>} shelfPlan
 * @property {number} shelfOrdinal
 * @property {number} feedCols
 * @property {AlbumInfo | null} currentAlbum
 * @property {MediaItem[]} albumRaw
 * @property {MediaItem[]} albumFiltered
 * @property {string | null} playerOrigin
 * @property {number} playerIndex
 * @property {boolean} playbackFailed
 * @property {boolean} isPlayerMini
 * @property {MediaItem[]} queue
 * @property {number[]} chapterTimes
 * @property {number} chapterToken
 * @property {string} quality
 * @property {Object<string, ProgressMark>} progress
 * @property {Object<string, FavoriteMark>} favMarks
 * @property {Object<string, ShortsFavoriteMark>} shortsFavMarks
 * @property {boolean} syncDirty
 * @property {boolean} syncSending
 * @property {number} syncGeneration
 * @property {number} syncLastPushAt
 * @property {number} syncLastPullAt
 * @property {number} syncBackoff
 * @property {string[]} favorites
 * @property {HistoryEntry[]} history
 * @property {Object<string, number>} historyRemoved
 * @property {ShortsFavoriteEntry[]} shortsFavs
 * @property {MediaItem[]} continueList
 * @property {PlaybackSettings} playback
 * @property {number[]} playedStack
 * @property {number} maxUploadBytes
 * @property {boolean} selectMode
 * @property {string[]} selected
 * @property {number} albumRendered
 * @property {boolean} mangaMode
 * @property {MediaItem[]} shortsPool
 * @property {number} shortsIndex
 * @property {number} shortsClipStart
 * @property {string} shortsSource
 * @property {boolean} shortsMuted
 * @property {number} shortsZoom
 * @property {boolean} shortsReady
 * @property {boolean} isScrubbing
 * @property {boolean} loading
 */

/** @type {AppState} */
var state = {
    tab: 'home',
    albums: [],
    allVideos: [],
    allVideosAt: 0,
    allPhotos: [],
    allPhotosAt: 0,
    trash: [],
    trashAt: 0,
    homeAll: [],        // シャッフル済み全動画
    homeFiltered: [],   // 検索適用後（フィードと再生リストの実体）
    homeRendered: 0,
    shortsDeck: [],     // 棚に配るショートの山札（描画中は固定）
    shelfPlan: {},      // 棚を挟むフィード位置
    shelfOrdinal: 0,    // 何枚目の棚か（山札を切り出す位置に使う）
    feedCols: 1,
    currentAlbum: null,
    albumRaw: [],
    albumFiltered: [],
    playerOrigin: null,
    playerIndex: 0,
    playbackFailed: false,   // 現在の動画が再生エラー中か（再生リストの「再生中」ラベルの出し分け用）
    isPlayerMini: false,
    queue: [],
    chapterTimes: [],   // 10等分サムネの各時刻（秒）
    chapterToken: 0,    // 動画を切り替えたら古い読み込みを打ち切るための番号
    quality: '1080p',
    progress: {},       // {videoID: {t: 秒, at: 最後に見た時刻}}
    // --- サーバー同期（websync.json）---
    favMarks: {},       // {videoID: {on, at}} お気に入りの正本。外した記録(on:false)も残す
    shortsFavMarks: {}, // {videoID: {on, t, at}} ショートお気に入りの正本
    syncDirty: false,   // サーバーへ送り残しがあるか
    syncSending: false, // PUT が飛んでいる最中か（同時発射を防ぐ）
    syncGeneration: 0,  // PUT中に追加更新されたかを判定する世代番号
    syncLastPushAt: 0,  // 直近の PUT 開始時刻。timeupdate の嵐で毎秒送らないための床
    syncLastPullAt: 0,  // 直近の GET 完了時刻
    syncBackoff: 0,     // 失敗時のバックオフ（ミリ秒）
    favorites: [],      // お気に入りのID（新しい順）。favMarks からの派生。直接 push/splice しない。変更は toggleFavorite 経由
    history: [],        // [{id, at}] 最後に開いた順
    historyRemoved: {}, // {videoID: 削除時刻} 他端末の古い履歴による復活を防ぐ
    shortsFavs: [],     // [{id, t, at}] shortsFavMarks からの派生。直接 push/splice しない。変更は toggleShortsFav 経由
    continueList: [],   // 「続きを見る」タブの再生リスト
    playback: { autoplay: true, repeat: 'off', shuffle: false, rate: 1, volume: 1, muted: false },
    playedStack: [],    // シャッフル中に「前へ」で辿るための履歴
    maxUploadBytes: 0,  // /server/status から取得（アップロード前のサイズ判定に使う）
    selectMode: false,
    selected: [],       // アルバム詳細で選択中のID
    albumRendered: 0,   // アルバム詳細の遅延描画で描き終えた件数
    mangaMode: localStorage.getItem('isMangaMode') === 'true',
    shortsPool: [],
    shortsIndex: 0,
    shortsClipStart: 0,
    shortsSource: '',
    shortsMuted: localStorage.getItem('shortsMuted') !== 'false',
    shortsZoom: parseInt(localStorage.getItem('shortsZoom') || '0', 10),
    shortsReady: false,
    isScrubbing: false,   // ショートのシークバーをドラッグ中か
    loading: false
};

var canHover = window.matchMedia('(hover: hover) and (pointer: fine)').matches;
var isDesktop = function () { return window.innerWidth >= 901; };
/**
 * @param {string} id
 */
/// id の要素は index.html に必ずある(ArkServerTests の WebClientElementIDTests が，el の引数に書いた id が
/// index.html にあることを確かめる)。そのため null ではなく HTMLElement として扱う。
/** @param {string} id @returns {HTMLElement} */
function el(id) { return /** @type {HTMLElement} */ (document.getElementById(id)); }
// 型を絞って DOM を取り出す(動作は el と同じ。checkJs の型検査のための別名: #56 の段階 3)。
/** @param {string} id @returns {HTMLInputElement} */
function elInput(id) { return /** @type {HTMLInputElement} */ (document.getElementById(id)); }
/** @param {string} id @returns {HTMLSelectElement} */
function elSelect(id) { return /** @type {HTMLSelectElement} */ (document.getElementById(id)); }
/** @param {string} id @returns {HTMLButtonElement} */
function elButton(id) { return /** @type {HTMLButtonElement} */ (document.getElementById(id)); }

// ======================= ユーティリティ =======================
/**
 * @param {unknown} s
 */
function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
        return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] || c;
    });
}

// ファイル名から拡張子・UUID・連番などを落として読みやすいタイトルにする（iOS版 cleanVideoTitle と同じ狙い）
/**
 * @param {string} name
 */
function cleanTitle(name) {
    var t = String(name || '').replace(/\.[^.\/\\]+$/, '');
    var orig = t;
    t = t.replace(/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/g, ' ');
    t = t.replace(/(^|[^A-Za-z0-9])(LINE_ALBUM_|IMG_|VID_|MVI_|DSC_|RPReplay_)/gi, '$1');
    t = t.replace(/(^|[^A-Za-z0-9])\d{6,}(?=[^A-Za-z0-9]|$)/g, '$1 ');
    t = t.replace(/_{2,}/g, '_').replace(/-{2,}/g, '-');
    t = t.replace(/\s+/g, ' ').replace(/^[\s_\-~〜\[\]()]+|[\s_\-~〜\[\]()]+$/g, '');
    return t || orig;
}

/**
 * @param {number} sec
 */
function formatDur(sec) {
    if (!sec || !isFinite(sec) || sec < 0) return '0:00';
    var total = Math.floor(sec), h = Math.floor(total / 3600), m = Math.floor((total % 3600) / 60), s = total % 60;
    var pad = function (/** @type {number} */ n) { return (n < 10 ? '0' : '') + n; };
    return h > 0 ? h + ':' + pad(m) + ':' + pad(s) : m + ':' + pad(s);
}

/**
 * @param {string} iso
 */
function timeAgo(iso) {
    if (!iso) return '';
    var d = new Date(iso);
    if (isNaN(d.getTime())) return '';
    var diff = (Date.now() - d.getTime()) / 1000;
    if (diff < 60) return 'たった今';
    if (diff < 3600) return Math.floor(diff / 60) + '分前';
    if (diff < 86400) return Math.floor(diff / 3600) + '時間前';
    if (diff < 2592000) return Math.floor(diff / 86400) + '日前';
    if (diff < 31536000) return Math.floor(diff / 2592000) + 'か月前';
    return Math.floor(diff / 31536000) + '年前';
}

// ======================= サーバー同期（websync.json） =======================
// 揃えるのは「その動画が自分にとって何か」＝視聴位置・お気に入り・履歴だけ。
// localStorage は今までどおり書き込みキャッシュとして残し、全ミューテーションは
// 同期的にそこへ書いたうえで dirty フラグを立てるだけにする。サーバーが落ちていても
// 送信に失敗しても、アプリの挙動は同期を入れる前とまったく同じに退化する。
var SYNC_KEY_MIGRATED = 'mms_sync_migrated';
var SYNC_DEBOUNCE = 2000;      // 旧 scheduleProgressSave と同じ間隔。書き込みの体感を変えないため
var SYNC_MIN_INTERVAL = 5000;  // PUT の発射間隔の下限。timeupdate の嵐で毎秒送らないための床
var SYNC_PULL_TTL = 30000;     // タブに戻ったとき、これより古ければ引き直す
var SYNC_BACKOFF_MAX = 60000;
/** @type {ReturnType<typeof setTimeout> | null} */
var syncPushTimer = null;

/**
 * @param {Object} o
 * @param {string} k
 */
function syncHasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

/// サーバーへ送る「クライアントの全体像」。再生の設定（音量・速度など）は端末に閉じるので入れない。
function buildSyncDoc() {
    return {
        schemaVersion: 1,
        progress: state.progress,
        favorites: state.favMarks,
        history: state.history,
        historyRemoved: state.historyRemoved,
        shortsFavs: state.shortsFavMarks
    };
}

/// favMarks から state.favorites（on:true を at 降順）を作り直す
function rebuildFavorites() {
    var out = [], id;
    for (id in state.favMarks) {
        if (!syncHasOwn(state.favMarks, id)) continue;
        if (state.favMarks[id] && state.favMarks[id].on) out.push(id);
    }
    out.sort(function (a, b) { return (state.favMarks[b].at || 0) - (state.favMarks[a].at || 0); });
    state.favorites = out;
}

/// shortsFavMarks から state.shortsFavs（[{id,t,at}] を at 降順）を作り直す
function rebuildShortsFavs() {
    var out = [], id, m;
    for (id in state.shortsFavMarks) {
        if (!syncHasOwn(state.shortsFavMarks, id)) continue;
        m = state.shortsFavMarks[id];
        if (m && m.on) out.push({ id: id, t: m.t || 0, at: m.at || 0 });
    }
    out.sort(function (a, b) { return b.at - a.at; });
    state.shortsFavs = out;
}

/// サーバーから受け取った内容を取り込む。置き換えではなく必ずマージする。
/// これがないと「サーバーが空／取得失敗のときローカルが消える」を防げない。
/// 規則はサーバー側 WebSyncStore.merge と同じ、キー単位の LWW（at の大きい方が勝つ）。
/**
 * @param {unknown} remote
 */
function mergeSyncDoc(remote) {
    if (!remote || typeof remote !== 'object') return false;
    var doc = /** @type {SyncDocWire} */ (remote);
    var changed = false, id, r, l, i, e;

    var rp = doc.progress || {};
    for (id in rp) {
        if (!syncHasOwn(rp, id)) continue;
        r = rp[id]; if (!r) continue;
        l = state.progress[id];
        if (!l || (r.at || 0) > (l.at || 0)) {
            state.progress[id] = { t: r.t || 0, at: r.at || 0 };
            changed = true;
        }
    }

    var rf = doc.favorites || {};
    for (id in rf) {
        if (!syncHasOwn(rf, id)) continue;
        r = rf[id]; if (!r) continue;
        l = state.favMarks[id];
        if (!l || (r.at || 0) > (l.at || 0)) {
            state.favMarks[id] = { on: !!r.on, at: r.at || 0 };
            changed = true;
        }
    }

    var rs = doc.shortsFavs || {};
    for (id in rs) {
        if (!syncHasOwn(rs, id)) continue;
        r = rs[id]; if (!r) continue;
        l = state.shortsFavMarks[id];
        if (!l || (r.at || 0) > (l.at || 0)) {
            state.shortsFavMarks[id] = { on: !!r.on, t: r.t || 0, at: r.at || 0 };
            changed = true;
        }
    }

    var rr = doc.historyRemoved || {};
    for (id in rr) {
        if (!syncHasOwn(rr, id)) continue;
        if (!syncHasOwn(state.historyRemoved, id) || (rr[id] || 0) > (state.historyRemoved[id] || 0)) {
            state.historyRemoved[id] = rr[id] || 0;
            changed = true;
        }
    }

    // 履歴は id ごとの max(at) を集め，それより新しい削除記録がある項目を除外する。
    var rh = doc.history || [];
    /** @type {Object<string, number>} */
    var best = {};
    var hChanged = changed;
    for (i = 0; i < state.history.length; i++) {
        e = state.history[i];
        if (!e || !e.id) continue;
        if ((state.historyRemoved[e.id] || 0) >= (e.at || 0)) continue;
        if (!syncHasOwn(best, e.id) || (e.at || 0) > best[e.id]) best[e.id] = e.at || 0;
    }
    for (i = 0; i < rh.length; i++) {
        e = rh[i];
        if (!e || !e.id) continue;
        if ((state.historyRemoved[e.id] || 0) >= (e.at || 0)) continue;
        if (!syncHasOwn(best, e.id) || (e.at || 0) > best[e.id]) { best[e.id] = e.at || 0; hChanged = true; }
    }
    if (hChanged) {
        var order = [];
        for (id in best) {
            if (!syncHasOwn(best, id)) continue;
            order.push({ id: id, at: best[id] });
        }
        order.sort(function (a, b) { return b.at - a.at; });
        if (order.length > HISTORY_MAX) order.length = HISTORY_MAX;
        state.history = order;
        changed = true;
    }

    if (changed) { rebuildFavorites(); rebuildShortsFavs(); }
    return changed;
}

/// localStorage へ書き戻す。お気に入り2種はマップ形で保存する（旧配列形は migrateLocalSync でしか読まない）。
function persistLocal() {
    // 視聴位置はトゥームストーン（t:0）も残す方式なので単調に増える。ここで古いものから捨てる。
    var ids = Object.keys(state.progress);
    if (ids.length > PROGRESS_MAX) {
        ids.sort(function (a, b) { return (state.progress[b].at || 0) - (state.progress[a].at || 0); });
        /** @type {Object<string, ProgressMark>} */
        var trimmed = {};
        for (var i = 0; i < PROGRESS_MAX; i++) trimmed[ids[i]] = state.progress[ids[i]];
        state.progress = trimmed;
    }
    writeJSON(PROGRESS_KEY, state.progress);
    writeJSON(FAV_KEY, state.favMarks);
    writeJSON(HISTORY_KEY, state.history);
    writeJSON(HISTORY_REMOVED_KEY, state.historyRemoved);
    writeJSON(SHORTFAV_KEY, state.shortsFavMarks);
}

/// 送り残しがあることを右下の小さな点で示す。トーストだと LAN が揺れるたびに鳴って邪魔になる。
function updateSyncDot() {
    var dot = el('sync-dot');
    if (dot) dot.classList.toggle('on', !!state.syncDirty);
}

/// すべてのミューテーションはここを通す。保存経路を1本にしないと、
/// 「localStorage だけ書けてサーバーには送られていない」状態の切り分けができなくなる。
function markDirty() {
    state.syncDirty = true;
    state.syncGeneration++;
    persistLocal();
    updateSyncDot();
    scheduleSyncPush();
}

function scheduleSyncPush() {
    if (syncPushTimer) return;
    var wait = SYNC_DEBOUNCE;
    var floor = state.syncLastPushAt + SYNC_MIN_INTERVAL - Date.now();
    if (floor > wait) wait = floor;
    if (state.syncBackoff > wait) wait = state.syncBackoff;
    syncPushTimer = setTimeout(function () {
        syncPushTimer = null;
        // 送信中なら重ねて撃たず、次の機会に回す（返ってきた結果で dirty が落ちる）
        if (state.syncSending) { scheduleSyncPush(); return; }
        pushSync(false);
    }, wait);
}

/// 全体像を PUT し、返ってきたマージ結果を取り込む。
/// 応答がマージ結果なので、PUT の直後に GET し直す必要がない（往復が半分になる）。
/// 失敗してもトーストは出さない。LAN が揺れるたびに通知が鳴る方が、同期していないことより不快。
/**
 * @param {boolean} [force]
 */
function pushSync(force) {
    if (!state.syncDirty) return;   // 送るものが無ければ何もしない
    if (state.syncSending) return;  // 同時発射を防ぐ
    if (!force && Date.now() - state.syncLastPushAt < SYNC_MIN_INTERVAL) { scheduleSyncPush(); return; }
    if (syncPushTimer) { clearTimeout(syncPushTimer); syncPushTimer = null; }
    state.syncSending = true;
    state.syncLastPushAt = Date.now();
    var sentGeneration = state.syncGeneration;
    api('/sync', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(buildSyncDoc())
    }).then(function (r) { return r.json(); }).then(function (merged) {
        state.syncSending = false;
        // PUT中に別のtimeupdate等が走っていれば、その更新は送信本文に入っていない。
        state.syncDirty = state.syncGeneration !== sentGeneration;
        state.syncBackoff = 0;
        state.syncLastPullAt = Date.now();  // マージ結果を受け取った＝引き直したのと同じ
        var changed = mergeSyncDoc(merged);
        if (changed) {
            persistLocal();
            // 一覧は作り直さず重ね物だけ差し替えるので、後追い反映でもスクロール位置が飛ばない
            refreshCardOverlays();
            if (state.tab === 'continue') renderContinue();
        }
        updateSyncDot();
        if (state.syncDirty) scheduleSyncPush();
    }).catch(function (err) {
        state.syncSending = false;
        // AuthError は api() がログインモーダルを出しているので、ここでは何もしない
        if (!(err instanceof AuthError)) {
            state.syncBackoff = state.syncBackoff ? Math.min(state.syncBackoff * 2, SYNC_BACKOFF_MAX) : SYNC_DEBOUNCE;
            scheduleSyncPush();
        }
        updateSyncDot();
    });
}

/// サーバーの内容を引き寄せてマージする。失敗は無視（ローカルのまま動く）。
function pullSync() {
    return api('/sync').then(function (r) { return r.json(); }).then(function (remote) {
        state.syncLastPullAt = Date.now();
        var changed = mergeSyncDoc(remote);
        persistLocal();
        if (changed) {
            refreshCardOverlays();
            if (state.tab === 'continue') renderContinue();
        }
        return changed;
    }).catch(function () { return false; });
}

/// ページ離脱時の最後の1回。unload では fetch が中断されるので beacon しか通せない。
/// ヘッダを付けられないため PIN は cookie 頼り（submitPIN が入れている）。
function flushSyncBeacon() {
    if (!state.syncDirty || !navigator.sendBeacon) return;
    try {
        var blob = new Blob([JSON.stringify(buildSyncDoc())], { type: 'application/json' });
        navigator.sendBeacon('/sync', blob);
    } catch (e) {}
}

// ======================= localStorage の小道具 =======================
/**
 * @param {string} key
 * @param {unknown} fallback
 */
function readJSON(key, fallback) {
    try {
        var v = JSON.parse(/** @type {string} */ (localStorage.getItem(key)));
        return (v === null || v === undefined) ? fallback : v;
    } catch (e) { return fallback; }
}
/**
 * @param {string} key
 * @param {unknown} value
 */
function writeJSON(key, value) {
    try { localStorage.setItem(key, JSON.stringify(value)); } catch (e) {}
}

// ======================= お気に入り / 履歴 =======================
var FAV_KEY = 'mms_favorites';
var HISTORY_KEY = 'mms_history';
var HISTORY_REMOVED_KEY = 'mms_history_removed';
var SHORTFAV_KEY = 'mms_shorts_favorites';
var HISTORY_MAX = 200;
var MIGRATION_AT_BASE = 1; // わざとほぼ epoch。移行分は「後の明示操作に必ず負ける」

/// 旧形式（裸の配列）のお気に入りを {id:{on,at}} のマップへ移す。
/// 配列だと「相手がまだ知らない」と「相手が外した」を区別できず、片方で外したお気に入りが
/// もう片方の古い配列で復活する。移行分に極端に古い at を振るのが要で、Date.now() を振ると
/// 「PC で昔つけたお気に入り」が「スマホで昨日外した記録」に勝って復活してしまう。
/// 読んだ値が配列かどうかで判断するので、フラグだけ先に立つ事故が起きても取りこぼさない。
function migrateLocalSync() {
    var fav = readJSON(FAV_KEY, null);
    if (Array.isArray(fav)) {
        /** @type {Object<string, FavoriteMark>} */
        var marks = {};
        for (var i = 0; i < fav.length; i++) {
            // 降順（新しい順）の並びを at の降順として保ったまま、全体を極端に古くする
            if (typeof fav[i] === 'string') marks[fav[i]] = { on: true, at: MIGRATION_AT_BASE + (fav.length - i) };
        }
        writeJSON(FAV_KEY, marks);
    }
    var sfav = readJSON(SHORTFAV_KEY, null);
    if (Array.isArray(sfav)) {
        /** @type {Object<string, ShortsFavoriteMark>} */
        var smarks = {};
        for (var j = 0; j < sfav.length; j++) {
            var e = sfav[j];
            // ショートは元から at を持っているのでそれを尊重する
            if (e && e.id) smarks[e.id] = { on: true, t: e.t || 0, at: e.at || MIGRATION_AT_BASE };
        }
        writeJSON(SHORTFAV_KEY, smarks);
    }
    // mms_history / mms_progress は形も at もそのままなので変換不要。
    // 旧 resume_<id> キーは移行しない。タイムスタンプが無く、他端末の本物の進捗と衝突したときに
    // 勝敗を決められないため。resumeSecondsFor の端末ローカルのフォールバックとして残す。
    try { localStorage.setItem(SYNC_KEY_MIGRATED, '1'); } catch (e2) {}
}

/**
 * @param {string} id
 */
function isFavorite(id) { return state.favorites.indexOf(id) >= 0; }
/**
 * @param {string} id
 */
function toggleFavorite(id) {
    var m = state.favMarks[id];
    var on = !(m && m.on);
    // 外した事実を {on:false, at} として残さないと、他端末の古い記録とマージしたときに復活する
    state.favMarks[id] = { on: on, at: Date.now() };
    rebuildFavorites();
    markDirty();
    return on;
}

/// 履歴は「最後に開いた順」。同じものは前の記録を消して先頭へ積み直す。
/**
 * @param {string} id
 */
function recordHistory(id) {
    for (var i = state.history.length - 1; i >= 0; i--) {
        if (state.history[i].id === id) state.history.splice(i, 1);
    }
    state.history.unshift({ id: id, at: Date.now() });
    if (state.history.length > HISTORY_MAX) state.history.length = HISTORY_MAX;
    markDirty();
}

/// ショートのお気に入りは「動画＋クリップ開始位置」で覚える（iOS版と同じ考え方）
/**
 * @param {string} id
 */
function shortsFavIndex(id) {
    for (var i = 0; i < state.shortsFavs.length; i++) if (state.shortsFavs[i].id === id) return i;
    return -1;
}
/**
 * @param {string} id
 * @param {number} [startTime]
 */
function toggleShortsFav(id, startTime) {
    var m = state.shortsFavMarks[id];
    var on = !(m && m.on);
    // 外したときも t を残す。他端末の古い記録とマージした際にクリップ位置が 0 に潰れないため
    state.shortsFavMarks[id] = { on: on, t: on ? (startTime || 0) : (m ? (m.t || 0) : 0), at: Date.now() };
    rebuildShortsFavs();
    markDirty();
    return on;
}

// ======================= 再生の設定 =======================
var PLAYBACK_KEY = 'mms_playback';
// 再生の設定は端末に閉じたまま同期しない。音量とミュートはその端末のスピーカー／イヤホンの
// 都合そのもので、Mac 側を 20% にしたせいで外出先のスマホまで 20% になるのは実害でしかない。
// 速度・自動再生・リピート・シャッフルも、その場のセッションで気軽に切り替えるものなので、
// 別端末の操作で再生中に勝手に変わる方が混乱が大きい。
// 同期するのは「その動画が自分にとって何か（見た位置・お気に入り・履歴）」だけ、
// 「この端末でどう再生するか」は同期しない、という切り分け。
// 同じ理由で state.mangaMode / shortsMuted / shortsZoom / state.quality も同期対象外。
function savePlayback() { writeJSON(PLAYBACK_KEY, state.playback); }

// ======================= 視聴位置の記録 =======================
// 旧版は resume_<id> に秒数だけ入れていた。並べ替えに「最後に見た時刻」が要るので
// 1つの辞書にまとめ直す。古いキーは読み取りだけ引き継ぐ。
var PROGRESS_KEY = 'mms_progress';
var PROGRESS_MAX = 300;
// 保存のデバウンスは markDirty()／scheduleSyncPush() に一本化した。
// localStorage 用とサーバー送信用で経路が2本あると、片方だけ発火する状態が生まれて切り分けできない。

function loadProgress() {
    try { return JSON.parse(localStorage.getItem(PROGRESS_KEY) || '{}') || {}; }
    catch (e) { return {}; }
}

/**
 * @param {MediaItem} video
 */
function resumeSecondsFor(video) {
    var entry = state.progress[video.id];
    // t<=0 は clearProgress が残した「見終わった」の記録。ここで legacy へ落とすと、
    // 消したはずの再開位置が旧 resume_ キーから蘇る。
    if (entry) return entry.t > 0 ? entry.t : 0;
    var legacy = parseFloat(localStorage.getItem('resume_' + video.id) || '0');
    return isFinite(legacy) ? legacy : 0;
}

/**
 * @param {MediaItem} video
 */
function progressFor(video) {
    if (!(video.duration > 0)) return 0;
    return Math.max(0, Math.min(1, resumeSecondsFor(video) / video.duration));
}

/**
 * @param {string} id
 * @param {number} seconds
 */
function setProgress(id, seconds) {
    state.progress[id] = { t: seconds, at: Date.now() };
    markDirty();
}

/// 「見終わった」はエントリの削除ではなくトゥームストーン（t:0）で残す。
/// 消してしまうと、まだ古い進捗を持っている別端末が「残り数秒」の再開位置を復活させ、
/// 続きを見るタブにも再登場する。isPartiallyWatched は progressFor 経由で t=0 → 0 と
/// 評価するので、既存の表示判定はそのまま正しく動く。
/**
 * @param {string} id
 */
function clearProgress(id) {
    state.progress[id] = { t: 0, at: Date.now() };
    localStorage.removeItem('resume_' + id);
    markDirty();
}

/// 見終わった／始めていないものにはバーを出さない
/**
 * @param {MediaItem} v
 */
function isPartiallyWatched(v) {
    var p = progressFor(v);
    return p > 0.02 && p < 0.98;
}

/**
 * @param {MediaItem} v
 */
function watchedBarHTML(v) {
    if (!isPartiallyWatched(v)) return '';
    return '<div class="watched"><div class="watched-fill" style="width:' +
        (progressFor(v) * 100).toFixed(1) + '%"></div></div>';
}

/**
 * @param {string} id
 */
function findVideoByID(id) {
    var pools = [state.homeAll, state.albumRaw, state.shortsPool];
    for (var p = 0; p < pools.length; p++) {
        for (var i = 0; i < pools[p].length; i++) if (pools[p][i].id === id) return pools[p][i];
    }
    return null;
}

/// 描画済みカードの重ね物（視聴済みバー・お気に入りのハート）だけ差し替える。
/// 一覧を作り直すとスクロール位置が飛ぶので、こちらで済ませる。
function refreshCardOverlays() {
    var nodes = document.querySelectorAll('[data-watch-id]');
    for (var i = 0; i < nodes.length; i++) {
        var id = /** @type {string} */ (nodes[i].getAttribute('data-watch-id'));

        var heart = nodes[i].querySelector('.fav-badge');
        if (isFavorite(id) && !heart) nodes[i].insertAdjacentHTML('beforeend', FAV_ICON);
        else if (!isFavorite(id) && heart) heart.remove();

        var v = findVideoByID(id);
        if (!v) continue;
        var bar = /** @type {HTMLElement | null} */ (nodes[i].querySelector('.watched'));
        if (!isPartiallyWatched(v)) { if (bar) bar.remove(); continue; }
        if (bar) /** @type {HTMLElement} */ (bar.firstElementChild).style.width = (progressFor(v) * 100).toFixed(1) + '%';
        else nodes[i].insertAdjacentHTML('beforeend', watchedBarHTML(v));
    }
}

/**
 * @template T
 * @param {T[]} arr
 * @returns {T[]}
 */
function shuffle(arr) {
    var a = arr.slice();
    for (var i = a.length - 1; i > 0; i--) {
        var j = Math.floor(Math.random() * (i + 1));
        var t = a[i]; a[i] = a[j]; a[j] = t;
    }
    return a;
}

/**
 * @param {MediaItem} v
 */
function isPhoto(v) { return v.mediaType === 'photo'; }
/**
 * @param {MediaItem} v
 */
function isShortVideo(v) { return !isPhoto(v) && v.duration > 0 && v.duration <= SHORT_MAX_DURATION; }
/**
 * @param {MediaItem} v
 */
function albumNameOf(v) {
    if (!v.parentAlbumID) return 'ライブラリ';
    for (var i = 0; i < state.albums.length; i++) {
        if (state.albums[i].id === v.parentAlbumID) return state.albums[i].name;
    }
    return 'ライブラリ';
}
/**
 * @param {string} id
 * @param {string} [q]
 */
function mediaURL(id, q) {
    // 「自動（HLS）」はサーバーがその場で変換して配信する（Safari の video 要素はそのまま再生できる）
    if (q === 'hls') return '/hls/' + encodeURIComponent(id) + '/master.m3u8';
    return '/video/' + encodeURIComponent(id) + (q ? '?q=' + q : '');
}
/** @type {boolean | null} */
var nativeHLSSupported = null;
/// この端末の video 要素が HLS をそのまま再生できるか（Safari・iOS）。Chrome などは hls.js が要るので対象外。
function supportsNativeHLS() {
    if (nativeHLSSupported === null) {
        nativeHLSSupported = document.createElement('video').canPlayType('application/vnd.apple.mpegurl') !== '';
    }
    return nativeHLSSupported;
}
// 縦横比を保つサムネ（iOS版と同じURLなのでサーバー側のキャッシュを共有できる）
/**
 * @param {string} id
 * @param {boolean} [original]
 */
function thumbURL(id, original) { return '/thumbnail/' + encodeURIComponent(id) + (original ? '?original=true' : ''); }

/**
 * @param {string} msg
 */
function toast(msg) {
    var t = /** @type {HTMLElement & {_timer?: number}} */ (el('toast'));
    t.textContent = msg;
    t.classList.add('show');
    clearTimeout(t._timer);
    t._timer = setTimeout(function () { t.classList.remove('show'); }, 2400);
}

// サムネ生成が間に合わないとサーバーは 202 で小さな仮画像を返す。少し待って取り直す。
window.thumbLoaded = function (img) {
    if (img.naturalWidth && img.naturalWidth < 80) {
        var n = (parseInt(img.dataset.retry || '0', 10)) + 1;
        if (n <= 3) {
            img.dataset.retry = String(n);
            var base = img.src.split('&_r=')[0];
            setTimeout(function () { img.src = base + '&_r=' + n; }, 2500 * n);
        }
    }
};
window.thumbFailed = function (img) {
    img.style.visibility = 'hidden';
    if (img.parentElement) img.parentElement.classList.add('thumb-fallback');
};
/**
 * @param {string} url
 * @param {string} cls
 */
function imgTag(url, cls) {
    return '<img class="' + esc(cls) + '" src="' + esc(url) + '" loading="lazy" decoding="async" data-thumb>';
}
// load / error は泡のように上へ伝わらないので，捕捉段階（第3引数 true）で document に 1 つだけ置く。
// HTML の属性（onload= など）に書くと，CSP でインラインのスクリプトを禁じたときに動かなくなる。
document.addEventListener('load', function (e) {
    var t = /** @type {HTMLImageElement | null} */ (e.target);
    if (t && t.tagName === 'IMG' && t.hasAttribute('data-thumb')) window.thumbLoaded(t);
}, true);
document.addEventListener('error', function (e) {
    var t = /** @type {HTMLImageElement | null} */ (e.target);
    if (t && t.tagName === 'IMG' && t.hasAttribute('data-thumb')) window.thumbFailed(t);
}, true);

// ======================= 通信 =======================
/** @constructor */
function AuthError() {}

/// サーバーに届かなかった（kind: 'network'）か，届いたが成功ではなかった（kind: 'http'）かを持つエラー。
/**
 * @param {number} status
 * @param {string} kind
 */
function ApiError(status, kind) {
    this.status = status;
    this.kind = kind;
    this.message = kind === 'network' ? 'network' : 'HTTP ' + status;
}
ApiError.prototype = Object.create(Error.prototype);
ApiError.prototype.constructor = ApiError;

/**
 * @param {string} path
 * @param {RequestInit} [opts]
 */
function api(path, opts) {
    return fetch(path, opts || {}).then(function (res) {
        noteReachable();   // 401 や 5xx でも，サーバーには届いている
        if (res.status === 401) { showLogin(true); throw new AuthError(); }
        if (!res.ok) throw new ApiError(res.status, 'http');
        return res;
    }, function () {
        // fetch が失敗する＝サーバーに届かない（スリープ，ネットワークの瞬断，サーバーの停止）。
        noteUnreachable();
        throw new ApiError(0, 'network');
    });
}

// ===== connection-core:begin（DOM に触れない純粋関数。ArkServerTests が JavaScriptCore で読み込んで確かめる）=====
var BACKOFF_STEPS_SECONDS = [1, 2, 4, 8, 15, 30];

/// 再接続の待ち時間（秒）。失敗のたびに倍に近づけ，30 秒で頭打ちにする（0 回目は 1 秒）。
/**
 * @param {number} attempt
 */
function backoffDelaySeconds(attempt) {
    var n = Math.max(0, Math.floor(attempt) || 0);
    return BACKOFF_STEPS_SECONDS[Math.min(n, BACKOFF_STEPS_SECONDS.length - 1)];
}

/// 失敗の原因を，利用者が次にすることが分かる文章にする。outage は「待てば直るかもしれない」もの。
/**
 * @param {string} kind
 * @param {number} status
 */
function describeFailure(kind, status) {
    if (kind === 'network') {
        return { cause: 'network', outage: true,
            message: 'サーバーに接続できません。Mac がスリープしているか，ネットワークが切れている可能性があります。' };
    }
    if (status === 403) {
        return { cause: 'forbidden', outage: false,
            message: 'このアドレスからのアクセスは許可されていません。Mac の ArkServer で，このアドレスを許可する設定を確認してください。' };
    }
    if (status === 503) {
        return { cause: 'unavailable', outage: false,
            message: 'ライブラリを読み込めません。Mac の ArkServer の画面で，エラーの内容を確認してください。' };
    }
    if (status >= 500) {
        return { cause: 'server', outage: false,
            message: 'サーバーでエラーが発生しました（HTTP ' + status + '）。しばらくしてからやり直してください。' };
    }
    return { cause: 'http', outage: false,
        message: 'サーバーからの応答が正しくありませんでした（HTTP ' + status + '）。' };
}

/// 画面上部のバナーの文言。secondsLeft は次の試行までの秒数。
/**
 * @param {number} secondsLeft
 * @param {boolean} [probing]
 */
function bannerMessage(secondsLeft, probing) {
    if (probing) return 'サーバーに再接続しています…';
    return 'サーバーに接続できません。' + Math.max(0, Math.ceil(secondsLeft)) + ' 秒後に再接続します。';
}
// ===== connection-core:end =====

// ===== remote-core:begin（DOM に触れない純粋関数。ArkServerTests が JavaScriptCore で読み込んで確かめる）=====
var REMOTE_SEEK_STEP_SECONDS = 10;
var REMOTE_SEEK_SCALE = 1000;          // シークバーの目盛り（0〜1000 で動画全体）
var REMOTE_ACTIONS = ['play', 'pause', 'togglePlayback', 'seekTo', 'seekBy', 'previous', 'next', 'setVolume', 'toggleMute', 'close'];
var REMOTE_VALUE_ACTIONS = ['seekTo', 'seekBy', 'setVolume'];

/**
 * @param {number} n
 * @param {number} lo
 * @param {number} hi
 */
function remoteClamp(n, lo, hi) { return Math.min(hi, Math.max(lo, n)); }

/**
 * @template T
 * @param {unknown} n
 * @param {T} fallback
 * @returns {number | T}
 */
function remoteFinite(n, fallback) {
    var x = Number(n);
    return (typeof n === 'number' || (typeof n === 'string' && n.trim() !== '')) && isFinite(x) ? x : fallback;
}

/// 秒を「m:ss」「h:mm:ss」にする。壊れた値は 0:00。
/**
 * @param {number} seconds
 */
function formatRemoteClock(seconds) {
    var n = remoteFinite(seconds, 0);
    var total = Math.floor(Math.max(0, n));
    var h = Math.floor(total / 3600);
    var m = Math.floor((total % 3600) / 60);
    var sec = total % 60;
    var ss = (sec < 10 ? '0' : '') + sec;
    if (h > 0) return h + ':' + (m < 10 ? '0' : '') + m + ':' + ss;
    return m + ':' + ss;
}

/// Mac の再生状態（GET /remote/playback の JSON）を，画面に出す値にする。
/**
 * @param {unknown} snapshot
 */
function remoteView(snapshot) {
    var idle = {
        available: false, title: '', position: '0:00', duration: '0:00', seekValue: 0,
        isPlaying: false, playLabel: '再生', canPrevious: false, canNext: false,
        volumePercent: 100, muted: false, muteLabel: '消音'
    };
    if (!snapshot || typeof snapshot !== 'object') return idle;
    var snap = /** @type {RemoteSnapshotWire} */ (snapshot);
    if (snap.isAvailable !== true) return idle;
    var duration = Math.max(0, remoteFinite(snap.duration, 0));
    var current = remoteClamp(remoteFinite(snap.currentTime, 0), 0, duration > 0 ? duration : Infinity);
    var playing = snap.isPlaying === true;
    var muted = snap.isMuted === true;
    return {
        available: true,
        title: typeof snap.title === 'string' ? snap.title : '',
        position: formatRemoteClock(current),
        duration: formatRemoteClock(duration),
        seekValue: duration > 0 ? Math.round(current / duration * REMOTE_SEEK_SCALE) : 0,
        isPlaying: playing,
        playLabel: playing ? '一時停止' : '再生',
        canPrevious: snap.canPlayPrevious === true,
        canNext: snap.canPlayNext === true,
        volumePercent: Math.round(remoteClamp(remoteFinite(snap.volume, 1), 0, 1) * 100),
        muted: muted,
        muteLabel: muted ? '消音を解除' : '消音'
    };
}

/// シークバーの目盛り（0〜1000）を，動画の秒にする。長さが分からないときは null（送らない）。
/**
 * @param {string} scaleValue
 * @param {unknown} duration
 */
function remoteSeekSeconds(scaleValue, duration) {
    var d = remoteFinite(duration, 0);
    if (!(d > 0)) return null;
    return remoteClamp(remoteFinite(scaleValue, 0), 0, REMOTE_SEEK_SCALE) / REMOTE_SEEK_SCALE * d;
}

/// POST /remote/playback/command の本文（JSON 文字列）。知らない操作や壊れた値は null（送らない）。
/// 値は，音量なら 0〜1 に，絶対位置なら 0 以上に丸める。
/**
 * @param {string} action
 * @param {unknown} [value]
 */
function remoteCommandBody(action, value) {
    if (REMOTE_ACTIONS.indexOf(action) < 0) return null;
    if (REMOTE_VALUE_ACTIONS.indexOf(action) < 0) return JSON.stringify({ action: action });
    var n = remoteFinite(value, null);
    if (n === null) return null;
    if (action === 'setVolume') n = remoteClamp(n, 0, 1);
    if (action === 'seekTo') n = Math.max(0, n);
    return JSON.stringify({ action: action, value: n });
}
// ===== remote-core:end =====

// ===== companion-core:begin（DOM に触れない純粋関数。ArkServerTests が JavaScriptCore で読み込んで確かめる）=====
// 手元の端末との連携（#147 字幕と A-B ループ・#152 手元で聴く・#153 引き継ぎとリアクション）。
var COMPANION_REACTION_EMOJI = ['👍', '😂', '😮', '😢', '❤️', '👏', '🔥', '❓'];   // サーバーの LiveReactionDeck.allowedEmoji と同じ
var COMPANION_REACTION_MESSAGE_MAX = 80;
var COMPANION_REACTION_AUTHOR_MAX = 24;
var WHISPER_SEEK_THRESHOLD_SECONDS = 0.35;   // これより大きくずれたら，なめらかに寄せずに飛ぶ
var WHISPER_DEADBAND_SECONDS = 0.02;         // これより小さなずれは直さない（速度を揺らさない）
var WHISPER_RATE_GAIN = 0.5;                 // ずれ 1 秒あたりの速度の補正
var WHISPER_RATE_MIN = 0.98;
var WHISPER_RATE_MAX = 1.02;
var WHISPER_OFFSET_LIMIT_MS = 500;           // イヤホンの遅れの手動補正の上限

/**
 * @template T
 * @param {unknown} n
 * @param {T} fallback
 * @returns {number | T}
 */
function companionFinite(n, fallback) {
    return typeof n === 'number' && isFinite(n) ? n : fallback;
}

/// サーバーの字幕（GET /remote/companion/subtitles の JSON）を確かめて，画面に出す形にする。壊れた行は捨てる。
/**
 * @param {unknown} wire
 * @returns {CompanionCue[]}
 */
function companionCues(wire) {
    if (!wire || typeof wire !== 'object') return [];
    var list = /** @type {{ cues?: unknown }} */ (wire).cues;
    if (!Array.isArray(list)) return [];
    /** @type {CompanionCue[]} */
    var out = [];
    for (var i = 0; i < list.length; i++) {
        var c = /** @type {CompanionCueWire | null} */ (list[i]);
        if (!c || typeof c !== 'object') continue;
        var start = companionFinite(c.start, null);
        var end = companionFinite(c.end, null);
        if (start === null || end === null || end < start || typeof c.primary !== 'string') continue;
        var loopStart = companionFinite(c.loopStart, start);
        var loopEnd = companionFinite(c.loopEnd, end);
        out.push({
            start: start,
            end: end,
            primary: c.primary,
            secondary: typeof c.secondary === 'string' ? c.secondary : '',
            loopStart: loopStart,
            loopEnd: loopEnd > loopStart ? loopEnd : end
        });
    }
    return out;
}

/// 再生位置 t（秒）に出ている字幕の番号。重なっていれば，あとから始まったもの。無ければ -1。
/// cues は開始の昇順。
/**
 * @param {CompanionCue[]} cues
 * @param {unknown} t
 */
function companionCueIndexAt(cues, t) {
    var time = companionFinite(t, null);
    if (time === null || !cues.length) return -1;
    // 開始が t 以下の最後の字幕を二分探索で探す
    var lo = 0, hi = cues.length - 1, found = -1;
    while (lo <= hi) {
        var mid = (lo + hi) >> 1;
        if (cues[mid].start <= time) { found = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    // 重なった字幕に備えて，少しだけさかのぼる
    for (var i = found, n = 0; i >= 0 && n < 8; i--, n++) {
        if (cues[i].end > time) return i;
    }
    return -1;
}

/// POST /remote/companion/command の本文（JSON 文字列）。知らない操作や壊れた値は null（送らない）。
/**
 * @param {string} action
 * @param {unknown} [first]
 * @param {unknown} [second]
 */
function companionCommandBody(action, first, second) {
    if (action === 'clearABLoop') return JSON.stringify({ action: action });
    if (action === 'setSubtitleOverlayHidden') return JSON.stringify({ action: action, hidden: first === true });
    if (action === 'setABLoop') {
        var start = companionFinite(first, null);
        var end = companionFinite(second, null);
        if (start === null || end === null || start < 0 || !(end > start)) return null;
        return JSON.stringify({ action: action, start: start, end: end });
    }
    return null;
}

/// この端末の ID。保存してあるものが正しい形ならそれを使い，だめなら作る。
/**
 * @param {unknown} saved
 * @param {string} randomPart
 */
function companionDeviceID(saved, randomPart) {
    if (typeof saved === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(saved)) return saved;
    return ('web-' + String(randomPart).replace(/[^A-Za-z0-9]/g, '')).slice(0, 64);
}

/// 手元の音声が合わせるべき位置（秒）。状態を受け取るまでにかかった時間（往復の半分と，受け取ってからの時間）だけ進め，
/// イヤホンの遅れの補正（ミリ秒。正の値は音を先に出す）を足す。位置が分からなければ null。
/**
 * @param {unknown} state
 * @param {number} rttSeconds
 * @param {number} sinceResponseSeconds
 * @param {number} offsetMs
 */
function whisperTarget(state, rttSeconds, sinceResponseSeconds, offsetMs) {
    if (!state || typeof state !== 'object') return null;
    var s = /** @type {CompanionStateWire} */ (state);
    var media = companionFinite(s.mediaTime, null);
    if (media === null) return null;
    var rate = companionFinite(s.rate, 1);
    if (!(rate > 0)) rate = 1;
    var target = media;
    if (s.isPlaying === true) {
        target += (Math.max(0, companionFinite(rttSeconds, 0)) / 2 + Math.max(0, companionFinite(sinceResponseSeconds, 0))) * rate;
    }
    var offset = Math.min(WHISPER_OFFSET_LIMIT_MS, Math.max(-WHISPER_OFFSET_LIMIT_MS, companionFinite(offsetMs, 0)));
    target += offset / 1000;
    var duration = companionFinite(s.duration, 0);
    if (duration > 0) target = Math.min(target, duration);
    return Math.max(0, target);
}

/// 手元の音声をどう合わせるか。大きくずれていれば飛び（seekTo），小さなずれは速度を 0.98〜1.02 倍の範囲で変えて寄せる。
/**
 * @param {number} target
 * @param {number} local
 * @param {unknown} macRate
 * @param {boolean} isPlaying
 * @returns {{ pause: boolean, seekTo: number | null, rate: number }}
 */
function whisperPlan(target, local, macRate, isPlaying) {
    var base = companionFinite(macRate, 1);
    if (!(base > 0)) base = 1;
    var error = target - local;
    var far = !isFinite(error) || Math.abs(error) > WHISPER_SEEK_THRESHOLD_SECONDS;
    if (!isPlaying) return { pause: true, seekTo: far ? target : null, rate: base };
    if (far) return { pause: false, seekTo: target, rate: base };
    if (Math.abs(error) < WHISPER_DEADBAND_SECONDS) return { pause: false, seekTo: null, rate: base };
    var factor = Math.min(WHISPER_RATE_MAX, Math.max(WHISPER_RATE_MIN, 1 + error * WHISPER_RATE_GAIN));
    return { pause: false, seekTo: null, rate: base * factor };
}

/// POST /remote/companion/reactions の本文（JSON 文字列）。選べない絵文字なら null（送らない）。
/// ひとことと名前は，改行を空白にして前後の空白を除き，上限の文字数で切る。
/**
 * @param {string} emoji
 * @param {unknown} message
 * @param {unknown} author
 */
function reactionBody(emoji, message, author) {
    if (COMPANION_REACTION_EMOJI.indexOf(emoji) < 0) return null;
    /**
     * @param {unknown} text
     * @param {number} max
     */
    function tidy(text, max) {
        var flat = String(typeof text === 'string' ? text : '').replace(/[\r\n\t]+/g, ' ').trim();
        return Array.from(flat).slice(0, max).join('');
    }
    return JSON.stringify({
        emoji: emoji,
        message: tidy(message, COMPANION_REACTION_MESSAGE_MAX),
        author: tidy(author, COMPANION_REACTION_AUTHOR_MAX)
    });
}
// ===== companion-core:end =====

// ======================= Mac リモコン（#122）=======================
// スマホのブラウザから，Mac のアプリで再生中の動画を操作する。状態は 1 秒ごとに取り直す
// （モーダルを開いている間だけ。画面が隠れている間は取らない）。
var REMOTE_POLL_MS = 1000;
var REMOTE_VOLUME_SEND_INTERVAL_MS = 150;
/** @type {{ timer: ReturnType<typeof setTimeout> | null, dragging: string | null, snapshot: RemoteSnapshotWire | null, lastVolumeSent: number, inflight: boolean }} */
var remote = { timer: null, dragging: null, snapshot: null, lastVolumeSent: 0, inflight: false };

/**
 * @param {string} text
 * @param {boolean} [isError]
 */
function remoteSetStatus(text, isError) {
    var box = el('remote-status');
    box.textContent = text;
    box.classList.toggle('error', !!isError);
}

/**
 * @param {unknown} snapshot
 */
function remoteRender(snapshot) {
    remote.snapshot = /** @type {RemoteSnapshotWire | null} */ (snapshot);
    var v = remoteView(snapshot);
    el('remote-now').classList.toggle('disabled', !v.available);
    if (v.available) remoteSetStatus(v.isPlaying ? 'Mac で再生中' : 'Mac で一時停止中', false);
    else remoteSetStatus('Mac で再生中の動画はありません。動画の画面の「Mac で再生」から始められます。', false);
    el('remote-title').textContent = v.title;
    el('remote-pos').textContent = v.position;
    el('remote-dur').textContent = v.duration;
    if (remote.dragging !== 'seek') elInput('remote-seek').value = String(v.seekValue);
    if (remote.dragging !== 'vol') elInput('remote-vol').value = String(v.volumePercent);
    elInput('remote-seek').setAttribute('aria-valuetext', v.position + ' / ' + v.duration);
    elInput('remote-vol').setAttribute('aria-valuetext', v.volumePercent + '%');
    el('remote-play').textContent = v.playLabel;
    elButton('remote-prev').disabled = !v.canPrevious;
    elButton('remote-next').disabled = !v.canNext;
    el('remote-mute').textContent = v.muteLabel;
}

/**
 * @param {unknown} [e]
 */
function remoteFailed(e) {
    if (e instanceof AuthError) { remoteCloseModal(); return; }   // ログイン画面が前面に出る
    var message = 'Mac の状態を取得できません。';
    if (e instanceof ApiError) message = describeFailure(e.kind, e.status).message;
    remoteSetStatus(message, true);
    el('remote-now').classList.add('disabled');
}

function remotePoll() {
    if (document.hidden || remote.inflight) return;
    remote.inflight = true;
    api('/remote/playback').then(function (r) { return r.json(); }).then(remoteRender, remoteFailed)
        .then(function () { remote.inflight = false; });
}

/**
 * @param {string} action
 * @param {unknown} [value]
 */
function remoteSend(action, value) {
    var body = remoteCommandBody(action, value);
    if (body === null) return;
    api('/remote/playback/command', {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: body
    }).then(function (r) { return r.json(); }).then(remoteRender, function (e) {
        if (e instanceof ApiError && e.status === 409) {
            // Mac に再生中の画面がない，または，その操作は今できない（先頭で「前へ」など）
            remoteSetStatus('Mac で再生中の動画がないか，その操作はできません。', true);
            remotePoll();
            return;
        }
        remoteFailed(e);
    });
}

/**
 * @param {KeyboardEvent} e
 */
function remoteKeydown(e) {
    if (e.key === 'Escape') remoteCloseModal();
}

function remoteOpenModal() {
    el('remote-modal').classList.add('open');
    remoteSetStatus('Mac の状態を確認しています…', false);
    clearInterval(remote.timer || undefined);
    remote.timer = setInterval(remotePoll, REMOTE_POLL_MS);
    document.addEventListener('keydown', remoteKeydown);
    remote.inflight = false;
    remotePoll();
    if (lensIsOpen()) lensStart();
    el('remote-close').focus();
}

function remoteCloseModal() {
    el('remote-modal').classList.remove('open');
    clearInterval(remote.timer || undefined);
    remote.timer = null;
    remote.dragging = null;
    document.removeEventListener('keydown', remoteKeydown);
    // 字幕の取り直しは止める（手元で聴くのは，閉じても続ける）
    lensStop();
}

/// 開いている動画を，Mac の画面で再生する（POST /remote/playback/open）。
/// 手元で観ていた位置から続けて再生する（#153）。Mac ですでに同じ動画を開いていれば，その位置へ移して再生する。
function macPlayCurrent() {
    var v = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!v || isPhoto(v)) return;
    var local = /** @type {HTMLVideoElement | null} */ (document.querySelector('#main-media'));
    var at = local && local.tagName === 'VIDEO' && isFinite(local.currentTime) ? local.currentTime : 0;
    /** @type {{ videoID: string, albumID?: string, startSeconds?: number }} */
    var payload = { videoID: v.id };
    if (state.playerOrigin === 'album' && state.currentAlbum && state.currentAlbum.id) payload.albumID = state.currentAlbum.id;
    if (at > 0) payload.startSeconds = at;
    var videoID = v.id;
    api('/remote/playback').then(function (r) { return r.json(); }).then(function (/** @type {RemoteSnapshotWire} */ snap) {
        if (snap && snap.isAvailable === true && snap.videoID === videoID) {
            // 同じ動画が Mac で開いているので，開き直さずに位置だけ合わせる
            var seek = remoteCommandBody('seekTo', at);
            var play = remoteCommandBody('play');
            var post = function (/** @type {string | null} */ body) {
                return body === null ? Promise.resolve(null) : api('/remote/playback/command', {
                    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: body
                });
            };
            return (at > 0 ? post(seek) : Promise.resolve(null)).then(function () { return post(play); });
        }
        return api('/remote/playback/open', {
            method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(payload)
        });
    }).then(function () {
        // 手元でも鳴ったままだと二重になるので，ここでは止める
        if (local && typeof local.pause === 'function') local.pause();
        toast('Mac で再生を始めました');
        remoteOpenModal();
    }, function (e) {
        if (e instanceof AuthError) return;
        if (e instanceof ApiError && e.status === 404) { toast('この動画は Mac で再生できません（見つかりません）'); return; }
        toast(e instanceof ApiError ? describeFailure(e.kind, e.status).message : 'Mac で再生を始められませんでした');
    });
}

function initRemote() {
    el('remote-btn').addEventListener('click', remoteOpenModal);
    el('remote-close').addEventListener('click', remoteCloseModal);
    el('remote-modal').addEventListener('click', function (e) { if (e.target === el('remote-modal')) remoteCloseModal(); });
    el('mac-play-btn').addEventListener('click', macPlayCurrent);
    el('remote-play').addEventListener('click', function () { remoteSend('togglePlayback'); });
    elButton('remote-prev').addEventListener('click', function () { remoteSend('previous'); });
    elButton('remote-next').addEventListener('click', function () { remoteSend('next'); });
    el('remote-back').addEventListener('click', function () { remoteSend('seekBy', -REMOTE_SEEK_STEP_SECONDS); });
    el('remote-fwd').addEventListener('click', function () { remoteSend('seekBy', REMOTE_SEEK_STEP_SECONDS); });
    el('remote-mute').addEventListener('click', function () { remoteSend('toggleMute'); });
    el('remote-stop').addEventListener('click', function () { remoteSend('close'); });

    // シークバー：動かしている間は状態の取り直しで戻されないようにし，離したとき（change）に送る
    elInput('remote-seek').addEventListener('input', function () {
        remote.dragging = 'seek';
        var secs = remote.snapshot ? remoteSeekSeconds(elInput('remote-seek').value, remote.snapshot.duration) : null;
        if (secs !== null) el('remote-pos').textContent = formatRemoteClock(secs);
    });
    elInput('remote-seek').addEventListener('change', function () {
        var secs = remote.snapshot ? remoteSeekSeconds(elInput('remote-seek').value, remote.snapshot.duration) : null;
        remote.dragging = null;
        if (secs !== null) remoteSend('seekTo', secs);
    });
    // 音量：動かしている間も，間引いて送る（離したときに最終値を送る）
    elInput('remote-vol').addEventListener('input', function () {
        remote.dragging = 'vol';
        var now = Date.now();
        if (now - remote.lastVolumeSent < REMOTE_VOLUME_SEND_INTERVAL_MS) return;
        remote.lastVolumeSent = now;
        remoteSend('setVolume', Number(elInput('remote-vol').value) / 100);
    });
    elInput('remote-vol').addEventListener('change', function () {
        remote.dragging = null;
        remoteSend('setVolume', Number(elInput('remote-vol').value) / 100);
    });
    document.addEventListener('visibilitychange', function () {
        if (!document.hidden && el('remote-modal').classList.contains('open')) remotePoll();
    });
}

// ======================= 手元の端末との連携（#147・#152・#153）=======================
// Mac リモコンの中から使う。字幕を手元で読んでタップで A-B ループ（#147），Mac を消音して手元で聴く（#152），
// Mac の再生を手元へ引き継ぐ・リアクションを Mac の画面へ送る（#153）。
var LENS_POLL_MS = 500;
var LENS_RETRY_MS = 3000;        // 字幕がまだ読み込まれていないときに取り直す間隔
var WHISPER_POLL_MS = 1000;
var COMPANION_DEVICE_KEY = 'mms_companion_device';
var WHISPER_OFFSET_KEY = 'mms_whisper_offset_ms';
/**
 * @type {{
 *   deviceID: string,
 *   lensTimer: ReturnType<typeof setInterval> | null, lensInflight: boolean, lensCues: CompanionCue[],
 *   lensVideoID: string, lensActive: number, lensLoadedAt: number, lensLoading: boolean,
 *   whisperAudio: HTMLAudioElement | null, whisperTimer: ReturnType<typeof setInterval> | null,
 *   whisperInflight: boolean, whisperVideoID: string, offsetMs: number
 * }}
 */
var companion = {
    deviceID: '',
    lensTimer: null, lensInflight: false, lensCues: [], lensVideoID: '', lensActive: -1, lensLoadedAt: 0, lensLoading: false,
    whisperAudio: null, whisperTimer: null, whisperInflight: false, whisperVideoID: '', offsetMs: 0
};

function companionEnsureDeviceID() {
    if (companion.deviceID) return companion.deviceID;
    var random = Math.random().toString(36).slice(2) + Date.now().toString(36);
    companion.deviceID = companionDeviceID(localStorage.getItem(COMPANION_DEVICE_KEY), random);
    localStorage.setItem(COMPANION_DEVICE_KEY, companion.deviceID);
    return companion.deviceID;
}

/**
 * @param {string} id
 * @param {string} text
 * @param {boolean} [isError]
 */
function companionSetStatus(id, text, isError) {
    var box = el(id);
    box.textContent = text;
    box.classList.toggle('error', !!isError);
}

/**
 * @param {string} [listener]
 * @returns {Promise<CompanionStateWire>}
 */
function companionFetchState(listener) {
    var path = '/remote/companion/state' + (listener ? '?listener=' + encodeURIComponent(listener) : '');
    return api(path).then(function (r) { return r.json(); });
}

/**
 * @param {string} action
 * @param {unknown} [first]
 * @param {unknown} [second]
 * @returns {Promise<void>}
 */
function companionSend(action, first, second) {
    var body = companionCommandBody(action, first, second);
    if (body === null) return Promise.resolve();
    return api('/remote/companion/command', {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: body
    }).then(function (r) { return r.json(); }).then(lensApplyState, function (e) {
        if (e instanceof AuthError) return;
        if (e instanceof ApiError && e.status === 409) {
            companionSetStatus('lens-status', 'Mac で再生中の動画がないか，その区間ではループできません。', true);
            return;
        }
        companionSetStatus('lens-status', 'Mac に送れませんでした。', true);
    });
}

// ----- 字幕を手元で読む（#147）-----

function lensIsOpen() {
    return el('remote-modal').classList.contains('open') && /** @type {HTMLDetailsElement} */ (el('lens-details')).open;
}

function lensStart() {
    if (companion.lensTimer) return;
    companionSetStatus('lens-status', '字幕を読み込んでいます…', false);
    companion.lensInflight = false;
    companion.lensTimer = setInterval(lensTick, LENS_POLL_MS);
    lensTick();
}

function lensStop() {
    clearInterval(companion.lensTimer || undefined);
    companion.lensTimer = null;
}

function lensTick() {
    if (document.hidden || companion.lensInflight) return;
    if (!lensIsOpen()) { lensStop(); return; }
    companion.lensInflight = true;
    companionFetchState().then(lensApplyState, function (e) {
        if (e instanceof AuthError) { lensStop(); return; }
        companionSetStatus('lens-status', 'Mac の状態を取得できません。', true);
    }).then(function () { companion.lensInflight = false; });
}

/**
 * @param {CompanionStateWire} state
 */
function lensApplyState(state) {
    if (!state || state.isAvailable !== true) {
        companion.lensVideoID = '';
        companion.lensCues = [];
        companion.lensActive = -1;
        el('lens-cues').innerHTML = '';
        companionSetStatus('lens-status', 'Mac で再生中の動画はありません。', false);
        return;
    }
    var videoID = typeof state.videoID === 'string' ? state.videoID : '';
    elInput('lens-hide-mac').checked = state.isSubtitleOverlayHidden === true;
    var loopStart = companionFinite(state.abLoopStart, null);
    var loopEnd = companionFinite(state.abLoopEnd, null);
    var looping = loopStart !== null && loopEnd !== null;
    elButton('lens-clear-loop').disabled = !looping;
    el('lens-loop').textContent = looping
        ? 'A-B ループ中 ' + formatRemoteClock(/** @type {number} */ (loopStart)) + '〜' + formatRemoteClock(/** @type {number} */ (loopEnd))
        : '';
    // 動画が変わった，またはまだ字幕が無い（Mac 側が読み込み中かもしれない）ときは取り直す
    var stale = videoID !== companion.lensVideoID ||
        (!companion.lensCues.length && Date.now() - companion.lensLoadedAt > LENS_RETRY_MS);
    if (stale && !companion.lensLoading) lensLoad(videoID);
    lensHighlight(companionCueIndexAt(companion.lensCues, state.mediaTime));
}

/**
 * @param {string} videoID
 */
function lensLoad(videoID) {
    companion.lensLoading = true;
    api('/remote/companion/subtitles').then(function (r) { return r.json(); }).then(function (/** @type {unknown} */ wire) {
        var w = /** @type {{ videoID?: unknown, secondaryName?: unknown }} */ (wire || {});
        companion.lensVideoID = typeof w.videoID === 'string' ? w.videoID : videoID;
        companion.lensCues = companionCues(wire);
        companion.lensLoadedAt = Date.now();
        companion.lensActive = -1;
        lensRender(typeof w.secondaryName === 'string');
    }, function (e) {
        if (!(e instanceof AuthError)) companionSetStatus('lens-status', '字幕を取得できませんでした。', true);
        companion.lensLoadedAt = Date.now();
    }).then(function () { companion.lensLoading = false; });
}

/**
 * @param {boolean} bilingual
 */
function lensRender(bilingual) {
    var cues = companion.lensCues;
    if (!cues.length) {
        el('lens-cues').innerHTML = '';
        companionSetStatus('lens-status', 'この動画には，Mac で表示中の字幕ファイル（.srt / .vtt）がありません。', false);
        return;
    }
    companionSetStatus('lens-status', (bilingual ? '対訳つき・' : '') + cues.length + ' 行。タップすると Mac でその区間をくり返します。', false);
    var html = '';
    for (var i = 0; i < cues.length; i++) {
        var c = cues[i];
        html += '<li><button type="button" class="lens-cue" data-index="' + i + '">' +
            '<span class="lens-time">' + esc(formatRemoteClock(c.start)) + '</span>' +
            '<span class="lens-primary">' + esc(c.primary) + '</span>' +
            (c.secondary ? '<span class="lens-secondary">' + esc(c.secondary) + '</span>' : '') +
            '</button></li>';
    }
    el('lens-cues').innerHTML = html;
}

/**
 * @param {number} index
 */
function lensHighlight(index) {
    if (index === companion.lensActive) return;
    var list = el('lens-cues');
    var old = list.querySelector('.lens-cue.active');
    if (old) old.classList.remove('active');
    companion.lensActive = index;
    if (index < 0) return;
    var node = list.querySelector('.lens-cue[data-index="' + index + '"]');
    if (!node) return;
    node.classList.add('active');
    node.scrollIntoView({ block: 'nearest' });
}

/**
 * @param {Event} e
 */
function lensTap(e) {
    var target = /** @type {HTMLElement | null} */ (e.target);
    var button = target ? /** @type {HTMLElement | null} */ (target.closest('.lens-cue')) : null;
    if (!button) return;
    var cue = companion.lensCues[Number(button.getAttribute('data-index'))];
    if (!cue) return;
    companionSend('setABLoop', cue.loopStart, cue.loopEnd);
}

// ----- 手元で聴く（#152）-----

function whisperActive() { return companion.whisperAudio !== null; }

function whisperRenderButton() {
    var on = whisperActive();
    el('whisper-toggle').textContent = on ? '手元で聴くのをやめる' : '手元で聴く';
    el('whisper-toggle').classList.toggle('btn-accent', !on);
}

function whisperStart() {
    var snap = remote.snapshot;
    var videoID = snap && snap.isAvailable === true && typeof snap.videoID === 'string' ? snap.videoID : '';
    if (!videoID) { companionSetStatus('whisper-status', 'Mac で再生中の動画はありません。', true); return; }
    // ブラウザで観ている動画が鳴っていると二重になるので止める
    var local = /** @type {HTMLVideoElement | null} */ (document.querySelector('#main-media'));
    if (local && typeof local.pause === 'function') local.pause();
    var audio = new Audio();
    audio.preload = 'auto';
    audio.src = mediaURL(videoID);
    companion.whisperAudio = audio;
    companion.whisperVideoID = videoID;
    // iPhone の Safari は，タップの直後でないと音を出させてくれないので，ここで再生を始めておく
    audio.play().catch(function () {});
    whisperRenderButton();
    companionSetStatus('whisper-status', '手元で聴く準備をしています…', false);
    api('/remote/companion/listen', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceID: companionEnsureDeviceID(), active: true })
    }).then(function () {
        if ('mediaSession' in navigator && typeof MediaMetadata === 'function') {
            navigator.mediaSession.metadata = new MediaMetadata({ title: snap && typeof snap.title === 'string' ? snap.title : '' });
        }
        clearInterval(companion.whisperTimer || undefined);
        companion.whisperTimer = setInterval(whisperTick, WHISPER_POLL_MS);
        whisperTick();
    }, function (e) {
        whisperStop(false);
        if (e instanceof AuthError) return;
        companionSetStatus('whisper-status', e instanceof ApiError && e.status === 409
            ? 'Mac で再生中の動画がないか，同時に聴ける端末の数を超えています。'
            : '手元で聴くのを始められませんでした。', true);
    });
}

/**
 * @param {boolean} notifyServer
 */
function whisperStop(notifyServer) {
    clearInterval(companion.whisperTimer || undefined);
    companion.whisperTimer = null;
    var audio = companion.whisperAudio;
    companion.whisperAudio = null;
    companion.whisperVideoID = '';
    if (audio) {
        audio.pause();
        audio.removeAttribute('src');
        audio.load();
    }
    whisperRenderButton();
    if (!notifyServer) return;
    companionSetStatus('whisper-status', '', false);
    api('/remote/companion/listen', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceID: companionEnsureDeviceID(), active: false })
    }).catch(function () {});
}

function whisperTick() {
    if (!companion.whisperAudio || companion.whisperInflight) return;
    var audio = /** @type {HTMLAudioElement} */ (companion.whisperAudio);
    companion.whisperInflight = true;
    var sentAt = performance.now();
    companionFetchState(companionEnsureDeviceID()).then(function (state) {
        var receivedAt = performance.now();
        if (companion.whisperAudio !== audio) return;   // 待っている間にやめた
        if (!state || state.isAvailable !== true || typeof state.videoID !== 'string') {
            whisperStop(true);
            companionSetStatus('whisper-status', 'Mac の再生が終わったので，手元で聴くのをやめました。', false);
            return;
        }
        if (state.videoID !== companion.whisperVideoID) {
            // Mac で次の動画へ移った
            companion.whisperVideoID = state.videoID;
            audio.src = mediaURL(state.videoID);
        }
        if (audio.readyState < 1) {
            companionSetStatus('whisper-status', '音声を読み込んでいます…', false);
            return;
        }
        var target = whisperTarget(state, (receivedAt - sentAt) / 1000, (performance.now() - receivedAt) / 1000, companion.offsetMs);
        if (target === null) return;
        var plan = whisperPlan(target, audio.currentTime, state.rate, state.isPlaying === true);
        if (plan.seekTo !== null) audio.currentTime = plan.seekTo;
        audio.playbackRate = plan.rate;
        if (plan.pause) {
            if (!audio.paused) audio.pause();
            companionSetStatus('whisper-status', 'Mac が一時停止中です。', false);
        } else {
            if (audio.paused) audio.play().catch(function () {
                companionSetStatus('whisper-status', '音を出せませんでした。「手元で聴く」をもう一度押してください。', true);
            });
            var drift = Math.round((target - audio.currentTime) * 1000);
            companionSetStatus('whisper-status', '手元で再生中（Mac は消音中）・ずれ ' + drift + ' ms', false);
        }
    }, function (e) {
        if (e instanceof AuthError) { whisperStop(false); return; }
        companionSetStatus('whisper-status', 'Mac の状態を取得できません。再接続を待っています…', true);
    }).then(function () { companion.whisperInflight = false; });
}

function whisperRenderOffset() {
    el('whisper-offset-value').textContent = (companion.offsetMs > 0 ? '+' : '') + companion.offsetMs + ' ms';
    elInput('whisper-offset').value = String(companion.offsetMs);
}

// ----- 引き継ぎとリアクション（#153）-----

/// Mac の再生を止めて，続きをこの端末のブラウザで観る。
function remoteGrab() {
    api('/remote/playback').then(function (r) { return r.json(); }).then(function (/** @type {RemoteSnapshotWire} */ snap) {
        if (!snap || snap.isAvailable !== true || typeof snap.videoID !== 'string') {
            remoteSetStatus('Mac で再生中の動画はありません。', true);
            return;
        }
        var videoID = snap.videoID;
        var at = remoteFinite(snap.currentTime, 0);
        if (whisperActive()) whisperStop(true);
        return api('/remote/playback/command', {
            method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ action: 'pause' })
        }).then(function () {
            // 開くときは保存した続きから始まるので，Mac の位置を続きとして書いてから開く
            if (at > 0) setProgress(videoID, at);
            remoteCloseModal();
            toast('Mac の再生を手元に引き継ぎました');
            openDeepLink(videoID);
        });
    }).catch(function (/** @type {unknown} */ e) {
        if (!(e instanceof AuthError)) remoteFailed(e);
    });
}

/**
 * @param {string} emoji
 */
function reactSend(emoji) {
    var body = reactionBody(emoji, elInput('react-message').value, elInput('react-author').value);
    if (body === null) return;
    localStorage.setItem('mms_react_author', elInput('react-author').value);
    api('/remote/companion/reactions', {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: body
    }).then(function () {
        elInput('react-message').value = '';
        companionSetStatus('react-status', emoji + ' を Mac の画面に送りました', false);
    }, function (e) {
        if (e instanceof AuthError) return;
        companionSetStatus('react-status', e instanceof ApiError && e.status === 409
            ? 'Mac で再生中の動画はありません。'
            : 'リアクションを送れませんでした。', true);
    });
}

function initCompanion() {
    var saved = Number(localStorage.getItem(WHISPER_OFFSET_KEY) || '0');
    companion.offsetMs = isFinite(saved) ? Math.max(-WHISPER_OFFSET_LIMIT_MS, Math.min(WHISPER_OFFSET_LIMIT_MS, saved)) : 0;
    whisperRenderOffset();
    whisperRenderButton();
    elInput('react-author').value = localStorage.getItem('mms_react_author') || '';

    el('lens-details').addEventListener('toggle', function () {
        if (lensIsOpen()) lensStart(); else lensStop();
    });
    el('lens-cues').addEventListener('click', lensTap);
    el('lens-clear-loop').addEventListener('click', function () { companionSend('clearABLoop'); });
    elInput('lens-hide-mac').addEventListener('change', function () {
        companionSend('setSubtitleOverlayHidden', elInput('lens-hide-mac').checked);
    });

    el('whisper-toggle').addEventListener('click', function () {
        if (whisperActive()) whisperStop(true); else whisperStart();
    });
    elInput('whisper-offset').addEventListener('input', function () {
        companion.offsetMs = Number(elInput('whisper-offset').value) || 0;
        localStorage.setItem(WHISPER_OFFSET_KEY, String(companion.offsetMs));
        whisperRenderOffset();
    });
    // タブを閉じるときは，聴くのをやめたことを伝える（届かなくても，しばらくするとサーバーが外す）
    window.addEventListener('pagehide', function () {
        if (!whisperActive() || !navigator.sendBeacon) return;
        var blob = new Blob([JSON.stringify({ deviceID: companionEnsureDeviceID(), active: false })], { type: 'application/json' });
        navigator.sendBeacon('/remote/companion/listen', blob);
    });

    el('remote-grab').addEventListener('click', remoteGrab);
    el('react-emoji').addEventListener('click', function (e) {
        var target = /** @type {HTMLElement | null} */ (e.target);
        var button = target ? target.closest('[data-emoji]') : null;
        if (button) reactSend(button.getAttribute('data-emoji') || '');
    });
}

// ======================= 接続状態（自動再接続）=======================
var PROBE_TIMEOUT_MS = 8000;
/** @type {{ online: boolean, attempt: number, timer: ReturnType<typeof setTimeout> | null, tick: ReturnType<typeof setTimeout> | null, nextAt: number, probing: boolean, viewFailed: boolean }} */
var conn = {
    online: true,        // 最後の通信でサーバーに届いたか
    attempt: 0,          // 続けて失敗した回数（待ち時間の計算に使う）
    timer: null,         // 次の試行のタイマー
    tick: null,          // バナーの秒数表示を進めるタイマー
    nextAt: 0,           // 次の試行の時刻
    probing: false,      // 試行の最中か
    viewFailed: false    // 一覧の読み込みが失敗したまま（復帰したら読み込み直す）
};

/**
 * @param {unknown} [e]
 */
function failureInfo(e) {
    if (e instanceof ApiError) return describeFailure(e.kind, e.status);
    return describeFailure('http', 0);
}

function renderConnBanner() {
    var banner = el('conn-banner');
    if (conn.online) { banner.hidden = true; return; }
    var left = Math.max(0, Math.ceil((conn.nextAt - Date.now()) / 1000));
    el('conn-text').textContent = bannerMessage(left, conn.probing);
    elButton('conn-retry').disabled = conn.probing;
    banner.hidden = false;
}

function noteUnreachable() {
    if (conn.online) { conn.online = false; conn.attempt = 0; }
    renderConnBanner();
    scheduleProbe();
}
function noteReachable() {
    if (!conn.online) recovered();
}

function scheduleProbe() {
    if (conn.timer || conn.probing) return;
    var delay = backoffDelaySeconds(conn.attempt);
    conn.nextAt = Date.now() + delay * 1000;
    conn.timer = setTimeout(probeNow, delay * 1000);
    if (!conn.tick) conn.tick = setInterval(renderConnBanner, 1000);
    renderConnBanner();
}

/// 何かしら HTTP の応答があれば「届いている」。PIN が要らず，必ずあって小さい manifest を取る
/// （存在しないパスだと，応答のたびにコンソールへ 404 が出てしまう）。
function probeServer() {
    var controller = typeof AbortController === 'function' ? new AbortController() : null;
    var timer = controller ? setTimeout(function () { /** @type {AbortController} */ (controller).abort(); }, PROBE_TIMEOUT_MS) : null;
    function done() { if (timer) clearTimeout(timer); }
    return fetch('/manifest.webmanifest', { cache: 'no-store', signal: controller ? controller.signal : undefined })
        .then(done, function (e) { done(); throw e; });
}

function probeNow() {
    clearTimeout(conn.timer || undefined);
    conn.timer = null;
    if (conn.probing) return;
    conn.probing = true;
    renderConnBanner();
    probeServer().then(function () {
        recovered();
    }, function () {
        conn.probing = false;
        conn.attempt++;
        scheduleProbe();
    });
}

/// 接続中と思っているときに，本当に届くかを 1 回だけ確かめる（タブに戻ったとき，動画が読み込みに失敗したとき）。
function verifyConnection() {
    if (!conn.online || conn.probing) return;
    probeServer().catch(function () { noteUnreachable(); });
}

function recovered() {
    clearTimeout(conn.timer || undefined); conn.timer = null;
    clearInterval(conn.tick || undefined); conn.tick = null;
    conn.probing = false;
    conn.attempt = 0;
    if (conn.online) return;
    conn.online = true;
    renderConnBanner();
    toast('接続が回復しました');
    resumeAfterOutage();
}

/// 復帰したときの後始末：止まっていた動画を続きから再開し，読み込みに失敗していた一覧を読み直す。
function resumeAfterOutage() {
    var video = /** @type {HTMLVideoElement} */ (document.querySelector('#main-media'));
    if (video && video.error && video.error.code === 2) reloadMediaKeepingPosition(video);
    var playerOpen = el('player-modal').classList.contains('open');
    if (conn.viewFailed && !playerOpen) {
        conn.viewFailed = false;
        boot(true);   // 一覧を読み直す（同期もここで追いつく）
        return;
    }
    pullSync().then(function () { if (state.syncDirty) pushSync(true); });
}

/**
 * @param {HTMLVideoElement} video
 */
function reloadMediaKeepingPosition(video) {
    var t = video.currentTime;
    var src = video.getAttribute('src');
    if (!src) return;
    hidePlaybackError();
    video.addEventListener('canplay', hidePlaybackError, { once: true });
    video.addEventListener('loadedmetadata', function () {
        if (t > 0) video.currentTime = t;
        video.play().catch(function () {});
    }, { once: true });
    video.src = src;
}

/// 一覧の読み込みに失敗したときの表示。接続が切れているなら「待っています」，それ以外は原因と「再試行」を出す。
/**
 * @param {HTMLElement} target
 * @param {unknown} [e]
 * @param {boolean} [asGridChild]
 */
function showLoadFailure(target, e, asGridChild) {
    conn.viewFailed = true;
    var info = failureInfo(e);
    var body = '<div>' + esc(info.outage ? 'サーバーへの接続を待っています…（復帰すると自動で読み込みます）' : info.message) + '</div>' +
        (info.outage ? '' : '<button class="pill" data-retry="1" type="button">再試行</button>');
    target.innerHTML = asGridChild ? '<div class="state-box" style="grid-column:1/-1">' + body + '</div>' : body;
}

/// 操作の失敗を知らせる。原因が分かるときは，その一言を添える。
/**
 * @param {unknown} e
 * @param {string} message
 */
function failToast(e, message) {
    var info = failureInfo(e);
    toast(info.cause === 'network' ? message + ' サーバーに接続できません。'
        : info.cause === 'forbidden' ? message + ' このアドレスは許可されていません。'
        : info.cause === 'unavailable' ? message + ' ライブラリを読み込めません。'
        : message);
}

function bindConnection() {
    elButton('conn-retry').addEventListener('click', function () { probeNow(); });
    document.addEventListener('click', function (e) {
        var t = /** @type {Element | null} */ (e.target);
        if (t && t.closest && t.closest('[data-retry]')) { conn.viewFailed = false; boot(true); }
    });
    window.addEventListener('online', function () { if (!conn.online) probeNow(); });
    window.addEventListener('offline', function () { noteUnreachable(); });
    document.addEventListener('visibilitychange', function () {
        if (document.visibilityState !== 'visible') return;
        if (!conn.online) probeNow(); else verifyConnection();
    });
}

// PIN を入力したことがあるか。入力前に出す案内に「PINが正しくありません」を出さないために使う。
var pinSubmitted = false;
/**
 * @param {boolean} [wrongPin]
 */
function showLogin(wrongPin) {
    el('login-modal').classList.add('open');
    el('login-error').textContent = (wrongPin && pinSubmitted) ? 'PINが正しくありません。' : '';
    setTimeout(function () { elInput('pin-input').focus(); }, 120);
}
function submitPIN() {
    var val = elInput('pin-input').value.trim();
    if (!val) return;
    pinSubmitted = true;
    // サーバーが HttpOnly の Cookie を発行する。Cookie があれば <img> / <video> のリクエストにも自動で付く。
    // JavaScript から Cookie を作ると HttpOnly にできず，XSS で PIN を読み取られうるため，サーバーに任せる。
    fetch('/login', { method: 'POST', headers: { 'X-Auth-PIN': val } }).then(function (res) {
        if (res.ok) {
            el('login-modal').classList.remove('open');
            elInput('pin-input').value = '';
            boot(true);
        } else {
            showLogin(true);
        }
    }).catch(function () {
        el('login-error').textContent = 'サーバーに接続できませんでした。';
    });
}

/**
 * @param {boolean} [force]
 */
function loadAlbums(force) {
    if (!force && state.albums.length) return Promise.resolve(state.albums);
    return api('/albums').then(function (r) { return r.json(); }).then(function (albums) {
        state.albums = albums;
        renderNavFoot();
        return albums;
    });
}

// ALL VIDEOS の中身＝ホーム／ショートの母集団。短時間キャッシュして往復を減らす。
/**
 * @param {boolean} [force]
 */
function loadAllVideos(force) {
    if (!force && state.allVideos.length && (Date.now() - state.allVideosAt) < ALL_MEDIA_TTL) {
        return Promise.resolve(state.allVideos);
    }
    return loadAlbums(force).then(function (albums) {
        var all = null;
        for (var i = 0; i < albums.length; i++) if (albums[i].name === 'ALL VIDEOS') all = albums[i];
        if (!all) return /** @type {MediaItem[]} */ ([]);
        return api('/albums/' + encodeURIComponent(all.id) + '/videos').then(function (r) { return r.json(); });
    }).then(function (list) {
        var vids = (list || []).filter(function (/** @type {MediaItem} */ v) { return !isPhoto(v); });
        if (vids.length) { state.allVideos = vids; state.allVideosAt = Date.now(); }
        return vids;
    });
}

/// ALL PHOTOS の中身。お気に入り・履歴に写真が混じるため別に持つ。
/**
 * @param {boolean} [force]
 */
function loadAllPhotos(force) {
    if (!force && state.allPhotos.length && (Date.now() - state.allPhotosAt) < ALL_MEDIA_TTL) {
        return Promise.resolve(state.allPhotos);
    }
    return loadAlbums(force).then(function (albums) {
        var ap = null;
        for (var i = 0; i < albums.length; i++) if (albums[i].name === 'ALL PHOTOS') ap = albums[i];
        if (!ap) return /** @type {MediaItem[]} */ ([]);
        return api('/albums/' + encodeURIComponent(ap.id) + '/videos').then(function (r) { return r.json(); });
    }).then(function (list) {
        var photos = list || [];
        if (photos.length) { state.allPhotos = photos; state.allPhotosAt = Date.now(); }
        return photos;
    });
}

/**
 * @param {boolean} [force]
 */
function loadTrash(force) {
    if (!force && state.trashAt && (Date.now() - state.trashAt) < ALL_MEDIA_TTL) {
        return Promise.resolve(state.trash);
    }
    return api('/trash').then(function (r) { return r.json(); }).then(function (items) {
        state.trash = items || [];
        state.trashAt = Date.now();
        return state.trash;
    });
}

function renderNavFoot() {
    var vids = 0, photos = 0;
    for (var i = 0; i < state.albums.length; i++) {
        if (state.albums[i].name === 'ALL VIDEOS') vids = state.albums[i].videoCount;
        if (state.albums[i].name === 'ALL PHOTOS') photos = state.albums[i].videoCount;
    }
    el('nav-foot').innerHTML = '動画 ' + vids + ' 本<br>写真 ' + photos + ' 枚<br>アルバム ' + state.albums.length + ' 個';
}

// ======================= タブ / 履歴 =======================
// keepAlbum: 履歴でアルバム詳細へ戻るときだけ true（詳細を閉じずに開き直す）
/**
 * @param {string} tab
 * @param {boolean} [push]
 * @param {boolean} [keepAlbum]
 */
function showTab(tab, push, keepAlbum) {
    state.tab = tab;
    var panels = ['home', 'continue', 'shorts', 'albums'];
    for (var i = 0; i < panels.length; i++) {
        el('panel-' + panels[i]).classList.toggle('active', panels[i] === tab);
    }
    var items = /** @type {NodeListOf<HTMLElement>} */ (document.querySelectorAll('.nav-item'));
    for (var j = 0; j < items.length; j++) {
        var isCurrent = items[j].dataset.tab === tab;
        items[j].classList.toggle('active', isCurrent);
        if (isCurrent) items[j].setAttribute('aria-current', 'page');
        else items[j].removeAttribute('aria-current');
    }
    document.body.classList.toggle('shorts-mode', tab === 'shorts');
    el('search-wrap').classList.toggle('hidden', tab === 'shorts');
    window.scrollTo(0, 0);

    if (tab !== 'shorts') pauseShorts();
    if (push !== false) history.pushState({ view: 'tab', tab: tab }, '', '#' + tab);

    if (tab === 'home') ensureHome();
    if (tab === 'continue') ensureContinue();
    if (tab === 'albums') ensureAlbums(keepAlbum);
    if (tab === 'shorts') ensureShorts();
}

/**
 * @param {boolean} [push]
 */
function applyLocation(push) {
    var h = (location.hash || '').replace(/^#/, '');
    if (h.indexOf('album/') === 0) { showTab('albums', false, true); openAlbum(h.slice(6), false); return; }
    if (h.indexOf('watch/') === 0) {
        // 共有された動画リンク。履歴の起点をホームに直してから重ねるので、
        // 「戻る」でサイトの外に出ずホームへ帰れる。
        var wantID = h.slice(6);
        history.replaceState({ view: 'tab', tab: 'home' }, '', '#home');
        showTab('home', false);
        openDeepLink(wantID);
        return;
    }
    if (h === 'shorts' || h === 'albums' || h === 'home' || h === 'continue') { showTab(h, push); return; }
    showTab('home', push);
}

/**
 * @param {MediaItem[]} list
 * @param {string} id
 */
function indexOfID(list, id) {
    for (var i = 0; i < list.length; i++) if (list[i].id === id) return i;
    return -1;
}

/// #watch/<id> で開かれたメディアを探して再生する。
/// 動画はホームの並びから、写真はホームに含まれないので ALL PHOTOS から探す。
/**
 * @param {string} id
 */
function openDeepLink(id) {
    ensureHome().then(function () {
        var idx = indexOfID(state.homeFiltered, id);
        if (idx >= 0) { openMedia('home', idx, true); return; }

        var photoAlbum = null;
        for (var i = 0; i < state.albums.length; i++) {
            if (state.albums[i].name === 'ALL PHOTOS') photoAlbum = state.albums[i];
        }
        if (!photoAlbum) { toast('このメディアは見つかりませんでした'); return; }
        showTab('albums', false, true);
        return openAlbum(photoAlbum.id, false).then(function () {
            var j = indexOfID(state.albumFiltered, id);
            if (j >= 0) openMedia('album', j, true);
            else toast('このメディアは見つかりませんでした');
        });
    }).catch(function (/** @type {unknown} */ e) {
        if (!(e instanceof AuthError)) failToast(e, 'このメディアは見つかりませんでした');
    });
}

window.addEventListener('popstate', function (e) {
    var st = e.state;
    if (el('player-modal').classList.contains('open') && (!st || st.view !== 'player')) {
        closePlayer(false);
        if (!st) return;
    }
    if (!st) { applyLocation(false); return; }
    if (st.view === 'tab') { showTab(st.tab, false); return; }
    if (st.view === 'album') { showTab('albums', false, true); openAlbum(st.id, false); return; }
    if (st.view === 'player') { showTab(st.tab || 'home', false, true); openMedia(st.origin, st.index, false); return; }
    applyLocation(false);
});

// ======================= ホームフィード =======================
// 直リンク（#watch/<id>）から待ち合わせるため、読み込み中の Promise を使い回す
/** @type {Promise<void> | null} */
var homeLoadPromise = null;
function ensureHome() {
    if (state.homeAll.length) return Promise.resolve();
    if (homeLoadPromise) return homeLoadPromise;
    el('home-state').classList.remove('hidden');
    homeLoadPromise = loadAllVideos(false).then(function (vids) {
        state.homeAll = shuffle(vids);
        applyHomeFilter();
    }).catch(function (e) {
        if (!(e instanceof AuthError)) showLoadFailure(el('home-state'), e);
    }).then(function () {
        homeLoadPromise = null;
    });
    return homeLoadPromise;
}

function applyHomeFilter() {
    var q = elInput('global-search').value.trim().toLowerCase();
    state.homeFiltered = q
        ? state.homeAll.filter(function (v) { return v.filename.toLowerCase().indexOf(q) >= 0; })
        : state.homeAll.slice();
    state.homeRendered = 0;
    el('home-feed').textContent = '';
    if (!state.homeFiltered.length) {
        el('home-state').classList.remove('hidden');
        el('home-state').innerHTML = '<div>' + (q ? '一致する動画がありません' : '動画がありません') + '</div>';
        return;
    }
    el('home-state').classList.add('hidden');
    // ショートの山札は読み込み（と検索・更新）のたびに切り直す。
    // 描画中は固定なので、スクロールで棚が作り直されても中身は動かない。
    state.shortsDeck = shuffle(state.homeFiltered.filter(isShortVideo));
    rerenderHomeFeed();
}

// ======================= 続きを見る（タブ） =======================
/// 途中まで見た動画だけを、最後に見た順に並べる。
/// このタブ専用の再生リストを作るので、開いた動画の「次の動画」も続きを見るの並びになる。
function ensureContinue() {
    el('continue-state').innerHTML = '<div class="spinner"></div><div>読み込み中...</div>';
    el('continue-state').classList.remove('hidden');
    return loadAllVideos(false).then(function () {
        renderContinue();
    }).catch(function (e) {
        if (e instanceof AuthError) return;
        showLoadFailure(el('continue-state'), e);
    });
}

function renderContinue() {
    var q = elInput('global-search').value.trim().toLowerCase();
    var items = [];
    for (var i = 0; i < state.allVideos.length; i++) {
        var v = state.allVideos[i];
        if (!isPartiallyWatched(v)) continue;
        if (q && v.filename.toLowerCase().indexOf(q) < 0) continue;
        var entry = state.progress[v.id];
        items.push({ v: v, at: entry ? (entry.at || 0) : 0 });
    }
    items.sort(function (a, b) { return b.at - a.at; });
    state.continueList = items.map(function (x) { return x.v; });

    var host = el('continue-feed');
    if (!state.continueList.length) {
        host.textContent = '';
        el('continue-state').classList.remove('hidden');
        el('continue-state').innerHTML = q
            ? '<div>一致する動画がありません</div>'
            : '<div class="crow-empty"><div class="big">途中まで見た動画はありません</div>' +
              '<div>再生の途中でやめた動画が、ここに並びます。</div></div>';
        return;
    }
    el('continue-state').classList.add('hidden');

    var html = '';
    for (var j = 0; j < state.continueList.length; j++) {
        var vid = state.continueList[j];
        var left = Math.max(0, vid.duration - resumeSecondsFor(vid));
        html += '<div class="feed-card" role="button" tabindex="0" data-action="play-continue" data-index="' + j + '">' +
            '<div class="feed-thumb" data-id="' + esc(vid.id) + '" data-watch-id="' + esc(vid.id) + '">' +
                imgTag(thumbURL(vid.id, true), '') +
                '<div class="badge-dur chip-on-media">残り ' + formatDur(left) + '</div>' +
                (isFavorite(vid.id) ? FAV_ICON : '') + watchedBarHTML(vid) + '</div>' +
            '<div class="feed-meta">' +
                '<div class="avatar"><svg class="ico-s" viewBox="0 0 24 24"><path d="M10 8.6 15.5 12 10 15.4zM21 6.5c-.2-1.7-.9-2.9-2.7-3.1C16.4 3.1 13.9 3 12 3s-4.4.1-6.3.4C3.9 3.6 3.2 4.8 3 6.5 2.9 7.7 2.8 9.3 2.8 12s.1 4.3.2 5.5c.2 1.7.9 2.9 2.7 3.1 1.9.3 4.4.4 6.3.4s4.4-.1 6.3-.4c1.8-.2 2.5-1.4 2.7-3.1.1-1.2.2-2.8.2-5.5s-.1-4.3-.2-5.5"/></svg></div>' +
                '<div class="feed-text">' +
                    '<div class="feed-title" title="' + esc(vid.filename) + '">' + esc(cleanTitle(vid.filename)) + '</div>' +
                    '<div class="feed-sub">' + esc(albumNameOf(vid)) + ' • ' + esc(timeAgo(vid.importDate)) + '</div>' +
                    '<div class="cw-left">' + Math.round(progressFor(vid) * 100) + '% 視聴済み</div>' +
                '</div>' +
            '</div></div>';
    }
    host.innerHTML = html;
}

function rerenderHomeFeed() {
    state.homeRendered = 0;
    state.shelfOrdinal = 0;
    state.feedCols = feedColumns();
    state.shelfPlan = buildShelfPlan(state.homeFiltered.length, state.feedCols);
    el('home-feed').textContent = '';
    renderHomeChunk();
}

/// フィードが何列で並んでいるか。棚の間隔をこれで決める。
function feedColumns() {
    if (!isDesktop()) return 1;
    var feed = el('home-feed');
    var tracks = getComputedStyle(feed).gridTemplateColumns.split(' ').filter(function (s) {
        return s && s !== 'none';
    }).length;
    if (tracks > 0) return tracks;
    return Math.max(1, Math.floor((feed.clientWidth || 0) / 326));
}

/// 棚を挟む位置をあらかじめ決める。
/// Mac は1行に何本も並ぶので「何本おき」で数えると棚だらけになる。行数で数える。
/**
 * @param {number} total
 * @param {number} cols
 */
function buildShelfPlan(total, cols) {
    /** @type {Object<number, boolean>} */
    var plan = {};
    if (total < 2) return plan;
    var at = cols > 1 ? cols * 2 - 1 : 1;   // Mac は横動画を2行見せてから最初の棚
    var seed = 12345;
    while (at < total) {
        plan[at] = true;
        seed = (Math.imul(seed, 1103515245) + 12345) | 0;
        at += cols > 1
            ? cols * (2 + (Math.abs(seed) % 3))   // Mac: 2〜4行おき
            : 4 + (Math.abs(seed) % 7);           // スマホ: 4〜10本おき（iOS版と同じ）
    }
    return plan;
}

/// 棚ごとに山札の違う区間を配る。
/// 棚ごとに無作為抽出すると偶然かぶるので、順に切り出して重複を避ける。
/**
 * @param {number} ordinal
 */
function shelfVideos(ordinal) {
    var deck = state.shortsDeck;
    if (!deck.length) return [];
    var per = Math.min(SHELF_SIZE, deck.length);
    // 山札が棚1枚に満たないときは全部出すしかないので、開始位置だけずらして並びを変える
    var stride = deck.length > per ? per : Math.max(1, Math.floor(deck.length / 3));
    var start = (ordinal * stride) % deck.length;
    var out = [];
    for (var i = 0; i < per; i++) out.push(deck[(start + i) % deck.length]);
    return out;
}

/**
 * @param {MediaItem} v
 * @param {number} index
 */
function feedCardHTML(v, index) {
    var dur = !isPhoto(v) && v.duration > 0 ? '<div class="badge-dur chip-on-media">' + formatDur(v.duration) + '</div>' : '';
    return '<div class="feed-card" role="button" tabindex="0" data-action="play-home" data-index="' + index + '">' +
        '<div class="feed-thumb" data-id="' + esc(v.id) + '" data-watch-id="' + esc(v.id) + '">' +
            imgTag(thumbURL(v.id, true), '') + dur +
            (isFavorite(v.id) ? FAV_ICON : '') + watchedBarHTML(v) + '</div>' +
        '<div class="feed-meta">' +
            '<div class="avatar"><svg class="ico-s" viewBox="0 0 24 24"><path d="M10 8.6 15.5 12 10 15.4zM21 6.5c-.2-1.7-.9-2.9-2.7-3.1C16.4 3.1 13.9 3 12 3s-4.4.1-6.3.4C3.9 3.6 3.2 4.8 3 6.5 2.9 7.7 2.8 9.3 2.8 12s.1 4.3.2 5.5c.2 1.7.9 2.9 2.7 3.1 1.9.3 4.4.4 6.3.4s4.4-.1 6.3-.4c1.8-.2 2.5-1.4 2.7-3.1.1-1.2.2-2.8.2-5.5s-.1-4.3-.2-5.5"/></svg></div>' +
            '<div class="feed-text">' +
                '<div class="feed-title" title="' + esc(v.filename) + '">' + esc(cleanTitle(v.filename)) + '</div>' +
                '<div class="feed-sub">' + esc(albumNameOf(v)) + ' • ' + esc(timeAgo(v.importDate)) + '</div>' +
            '</div>' +
        '</div></div>';
}

/**
 * @param {number} ordinal
 */
function shelfHTML(ordinal) {
    var items = shelfVideos(ordinal);
    if (!items.length) return '';
    var cards = '';
    for (var i = 0; i < items.length; i++) {
        var v = items[i];
        cards += '<div class="short-card" role="button" tabindex="0" data-action="play-short" data-id="' + esc(v.id) + '">' +
            '<div class="short-thumb">' + imgTag(thumbURL(v.id, true), '') +
                '<div class="badge-dur chip-on-media">' + formatDur(v.duration) + '</div></div>' +
            '<div class="short-title">' + esc(cleanTitle(v.filename)) + '</div></div>';
    }
    return '<div class="shelf">' +
        '<div class="shelf-head"><span class="ico"><svg class="ico" viewBox="0 0 24 24" fill="currentColor"><path d="M13.4 2.1c.5 2.7-.7 4.1-2.1 5.6-1.6 1.7-3.5 3.3-3.5 6.2a6.2 6.2 0 0 0 12.4 0c0-2.2-1-4.2-2.5-5.8.1 1.7-.5 3-1.7 3.7.8-3.8-1.1-7.4-2.6-9.7"/></svg></span>おすすめショート</div>' +
        '<div class="shelf-row">' + cards + '</div></div>';
}

function renderHomeChunk() {
    var list = state.homeFiltered;
    if (state.homeRendered >= list.length) return;
    var end = Math.min(state.homeRendered + FEED_CHUNK, list.length);
    var hasShorts = state.shortsDeck.length > 0;
    var html = '';
    for (var i = state.homeRendered; i < end; i++) {
        html += feedCardHTML(list[i], i);
        if (hasShorts && state.shelfPlan[i]) {
            html += shelfHTML(state.shelfOrdinal);
            state.shelfOrdinal++;
        }
    }
    // 動画が少なく棚を挟む位置が取れなかったときは、最後に1枚だけ付ける
    if (end === list.length && hasShorts && state.shelfOrdinal === 0) {
        html += shelfHTML(0);
        state.shelfOrdinal++;
    }
    el('home-feed').insertAdjacentHTML('beforeend', html);
    state.homeRendered = end;
}

var feedObserver = new IntersectionObserver(function (entries) {
    if (entries[0].isIntersecting && state.tab === 'home') renderHomeChunk();
}, { rootMargin: '900px' });

// --- Mac だけ: サムネにカーソルを乗せるとミュートで先読み再生（YouTube のプレビューと同じ） ---
/** @type {{ timer: ReturnType<typeof setTimeout> | null, node: HTMLVideoElement | null }} */
var preview = { timer: null, node: null };
function clearPreview() {
    clearTimeout(preview.timer || undefined);
    if (preview.node) {
        preview.node.pause();
        preview.node.removeAttribute('src');
        preview.node.load();
        preview.node.remove();
        preview.node = null;
    }
}
/**
 * @param {HTMLElement} thumb
 */
function attachPreview(thumb) {
    if (!canHover || !isDesktop()) return;
    clearPreview();
    preview.timer = setTimeout(function () {
        if (!document.body.contains(thumb)) return;
        var v = document.createElement('video');
        v.muted = true; v.playsInline = true; v.preload = 'auto'; v.loop = true;
        v.src = mediaURL(/** @type {string} */ (thumb.dataset.id));
        v.addEventListener('loadedmetadata', function () {
            if (v.duration && isFinite(v.duration) && v.duration > 20) v.currentTime = v.duration * 0.1;
        });
        v.play().catch(function () {});
        thumb.appendChild(v);
        preview.node = v;
    }, 700);
}

// ======================= アルバム =======================
/**
 * @param {boolean} [keepAlbum]
 */
function ensureAlbums(keepAlbum) {
    // アルバムタブに戻ってきたのに詳細が開いたまま、を防ぐ
    if (!keepAlbum && state.currentAlbum) closeAlbum();
    if (el('albums-list').dataset.loaded === '1') { refreshVirtualCounts(); filterAlbums(); return; }
    el('albums-list').innerHTML = '<div class="state-box"><div class="spinner"></div><div>読み込み中...</div></div>';
    loadAlbums(false).then(renderAlbums).catch(function (e) {
        if (e instanceof AuthError) return;
        showLoadFailure(el('albums-list'), e, true);
    });
}

// ブラウザ側だけで組み立てる「仮想アルバム」。サーバーは関与しない（iOS版と同じ考え方）。
var VIRTUAL_ALBUMS = [
    { id: 'HISTORY', name: '再生履歴', type: 'video',
      icon: '<path d="M12 3a9 9 0 1 0 9 9h-2a7 7 0 1 1-7-7zm1 4h-2v6l5 3 1-1.7-4-2.3z"/>' },
    { id: 'FAVORITES', name: 'お気に入り', type: 'video',
      icon: '<path d="M12 21S3.5 14.6 3.5 9.2A4.7 4.7 0 0 1 12 6.3a4.7 4.7 0 0 1 8.5 2.9C20.5 14.6 12 21 12 21"/>' },
    { id: 'SHORTS_FAVORITES', name: 'ショートのお気に入り', type: 'video',
      icon: '<path d="M13.4 2.1c.5 2.7-.7 4.1-2.1 5.6-1.6 1.7-3.5 3.3-3.5 6.2a6.2 6.2 0 0 0 12.4 0c0-2.2-1-4.2-2.5-5.8.1 1.7-.5 3-1.7 3.7.8-3.8-1.1-7.4-2.6-9.7"/>' },
    { id: 'TRASH', name: 'ゴミ箱', type: 'mixed',
      icon: '<path d="M7 21a2 2 0 0 1-2-2V7h14v12a2 2 0 0 1-2 2zm1-3h2V10H8zm6 0h2V10h-2zM4 4h5l1-1h4l1 1h5v2H4z"/>' }
];
/**
 * @param {string} id
 */
function isVirtualAlbumID(id) {
    for (var i = 0; i < VIRTUAL_ALBUMS.length; i++) if (VIRTUAL_ALBUMS[i].id === id) return true;
    return false;
}
/**
 * @param {string} id
 */
function virtualAlbumCount(id) {
    if (id === 'HISTORY') return state.history.length;
    if (id === 'FAVORITES') return state.favorites.length;
    if (id === 'SHORTS_FAVORITES') return state.shortsFavs.length;
    return state.trash.length;
}
/// 一覧のHTMLは使い回すので、お気に入り・履歴が増えても件数だけは貼り替える
function refreshVirtualCounts() {
    for (var i = 0; i < VIRTUAL_ALBUMS.length; i++) {
        var badge = el('albums-list').querySelector('.album-card[data-id="' + VIRTUAL_ALBUMS[i].id + '"] .album-count');
        if (badge) badge.textContent = String(virtualAlbumCount(VIRTUAL_ALBUMS[i].id));
    }
}

function virtualAlbumCards() {
    var html = '';
    for (var i = 0; i < VIRTUAL_ALBUMS.length; i++) {
        var a = VIRTUAL_ALBUMS[i];
        html += '<div class="album-card" role="button" tabindex="0" data-action="open-album" data-id="' + a.id +
                '" data-name="' + esc(a.name.toLowerCase()) + '">' +
            '<div class="album-thumb"><div class="album-empty">' +
                '<svg viewBox="0 0 24 24" fill="currentColor">' + a.icon + '</svg></div>' +
                '<div class="album-count chip-on-media">' + virtualAlbumCount(a.id) + '</div></div>' +
            '<div class="album-name">' + esc(a.name) + '</div></div>';
    }
    return html;
}

/// 仮想アルバムの中身を、ローカルの記録と全件リストから組み立てる
/**
 * @param {string} id
 */
function virtualAlbumContents(id) {
    if (id === 'TRASH') return loadTrash(true);
    // 写真もお気に入り・履歴に入りうるので、動画と写真の両方から引く
    return Promise.all([loadAllVideos(false), loadAllPhotos(false)]).then(function (pair) {
        var pool = pair[0].concat(pair[1]);
        /** @type {Object<string, MediaItem>} */
        var byID = {};
        for (var i = 0; i < pool.length; i++) byID[pool[i].id] = pool[i];
        var out = [], j;
        if (id === 'HISTORY') {
            for (j = 0; j < state.history.length; j++) {
                if (byID[state.history[j].id]) out.push(byID[state.history[j].id]);
            }
        } else if (id === 'FAVORITES') {
            for (j = 0; j < state.favorites.length; j++) {
                if (byID[state.favorites[j]]) out.push(byID[state.favorites[j]]);
            }
        } else {
            for (j = 0; j < state.shortsFavs.length; j++) {
                if (byID[state.shortsFavs[j].id]) out.push(byID[state.shortsFavs[j].id]);
            }
        }
        return out;
    });
}

function renderAlbums() {
    var lib = '', vid = '', pho = '', hasVid = false, hasPho = false;
    for (var i = 0; i < state.albums.length; i++) {
        var a = state.albums[i];
        var inner = a.coverVideoID
            ? imgTag(thumbURL(a.coverVideoID, false), '')
            : '<div class="album-empty"><svg viewBox="0 0 24 24" fill="currentColor"><path d="M10 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-8z"/></svg></div>';
        var card = '<div class="album-card" role="button" tabindex="0" data-action="open-album" data-id="' + esc(a.id) + '" data-name="' + esc(a.name.toLowerCase()) + '">' +
            '<div class="album-thumb">' + inner + '<div class="album-count chip-on-media">' + a.videoCount + '</div></div>' +
            '<div class="album-name' + (a.type === 'photo' ? ' photo' : '') + '">' + esc(a.name) + '</div></div>';
        if (a.name === 'ALL VIDEOS' || a.name === 'ALL PHOTOS' || a.type === 'mixed') lib += card;
        else if (a.type === 'photo') { pho += card; hasPho = true; }
        else { vid += card; hasVid = true; }
    }
    var html = '<div class="toolbar"><button class="pill btn-accent" id="new-album-btn">＋ 新規アルバム</button></div>';
    html += '<div class="section-title">マイライブラリ</div><div class="album-grid">' + virtualAlbumCards() + '</div>';
    html += '<div class="section-title">ライブラリ</div><div class="album-grid">' + lib + '</div>';
    if (hasVid) html += '<div class="section-title">動画アルバム</div><div class="album-grid">' + vid + '</div>';
    if (hasPho) html += '<div class="section-title">写真アルバム</div><div class="album-grid">' + pho + '</div>';
    el('albums-list').innerHTML = html;
    el('albums-list').dataset.loaded = '1';
    el('new-album-btn').addEventListener('click', openCreateAlbum);
    loadTrash(false).then(refreshVirtualCounts).catch(function () {});
    filterAlbums();
}

// ======================= アルバムの作成 =======================
function openCreateAlbum() {
    elInput('create-name').value = '';
    el('create-error').textContent = '';
    el('create-modal').classList.add('open');
    setTimeout(function () { elInput('create-name').focus(); }, 100);
}

function submitCreateAlbum() {
    var name = elInput('create-name').value.trim();
    if (!name) { el('create-error').textContent = '名前を入力してください。'; return; }
    // サーバーは ALL VIDEOS / ALL PHOTOS と同名を弾いて何も作らないので、手前で伝える
    if (name === 'ALL VIDEOS' || name === 'ALL PHOTOS') {
        el('create-error').textContent = 'この名前は使えません。';
        return;
    }
    for (var i = 0; i < state.albums.length; i++) {
        if (state.albums[i].name === name) { el('create-error').textContent = '同じ名前のアルバムがあります。'; return; }
    }
    elButton('create-ok').disabled = true;
    api('/albums/create', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: name, type: elSelect('create-type').value })
    }).then(function () {
        el('create-modal').classList.remove('open');
        toast('「' + name + '」を作成しました');
        return reloadAlbumList();
    }).catch(function (e) {
        if (!(e instanceof AuthError)) el('create-error').textContent = '作成に失敗しました。';
    }).then(function () { elButton('create-ok').disabled = false; });
}

/// アルバム一覧を作り直す（作成・アップロード後に件数を合わせるため）
function reloadAlbumList() {
    el('albums-list').dataset.loaded = '';
    return loadAlbums(true).then(renderAlbums).catch(function () {});
}

// ======================= アルバムの選択シート =======================
/** @type {(function(AlbumInfo): void) | null} */
var pickerChoice = null;

/// 移動先などを選ばせる。onPick には選ばれたアルバムを渡す。
/**
 * @param {string} title
 * @param {string | null} excludeID
 * @param {function(AlbumInfo): void} onPick
 * @param {boolean} [customOnly]
 */
function openAlbumPicker(title, excludeID, onPick, customOnly) {
    var html = '';
    for (var i = 0; i < state.albums.length; i++) {
        var a = state.albums[i];
        if (a.id === excludeID) continue;
        if (customOnly && isSystemAlbum(a)) continue;
        html += '<button class="sheet-item" data-pick="' + esc(a.id) + '">' +
            esc(a.name) + '<span class="count">' + a.videoCount + '</span></button>';
    }
    if (!html) html = '<div style="color:var(--text-2); font-size:13px">選べるアルバムがありません。</div>';
    el('picker-title').textContent = title;
    el('picker-list').innerHTML = html;
    pickerChoice = onPick;
    el('picker-modal').classList.add('open');
}

function closeAlbumPicker() {
    el('picker-modal').classList.remove('open');
    pickerChoice = null;
}

/**
 * @param {AlbumInfo} album
 */
function isSystemAlbum(album) {
    return !!album && (album.name === 'ALL VIDEOS' || album.name === 'ALL PHOTOS');
}

function renameCurrentAlbum() {
    var album = /** @type {AlbumInfo} */ (state.currentAlbum);
    if (!album || isVirtualAlbumID(album.id) || isSystemAlbum(album)) return;
    var value = prompt('新しいアルバム名を入力してください。', album.name);
    if (value === null) return;
    value = value.trim();
    if (!value || value.length > 80 || value === 'ALL VIDEOS' || value === 'ALL PHOTOS') {
        toast('そのアルバム名は使えません');
        return;
    }
    api('/albums/' + encodeURIComponent(album.id) + '/rename', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ name: value })
    }).then(function () {
        album.name = /** @type {string} */ (value);
        el('detail-title').textContent = value;
        toast('アルバム名を変更しました');
        return reloadAlbumList();
    }).catch(function (e) {
        if (!(e instanceof AuthError)) failToast(e, '同名のアルバムがあるか，名前を変更できませんでした');
    });
}

function deleteCurrentAlbum() {
    var album = /** @type {AlbumInfo} */ (state.currentAlbum);
    if (!album || isVirtualAlbumID(album.id) || isSystemAlbum(album)) return;
    var choice = prompt(
        '「' + album.name + '」の削除方法を番号で選んでください。\n' +
        '1: アルバムだけ削除（中身を残す）\n' +
        '2: 中身をアプリ内のゴミ箱へ\n' +
        '3: 中身ごと完全に削除\n' +
        '4: 中身の実ファイルをMacのゴミ箱へ移動',
        '1'
    );
    if (choice === null) return;
    /** @type {Object<string, string>} */
    var disposalByChoice = { '1': 'keep', '2': 'appTrash', '3': 'complete', '4': 'systemTrash' };
    var disposal = disposalByChoice[choice.trim()];
    if (!disposal) { toast('1〜4の番号を入力してください'); return; }
    if (disposal === 'complete' && !confirm('中身を完全に削除します。アプリ管理内のファイルは元に戻せません。よろしいですか？')) return;
    if (disposal === 'systemTrash' && !confirm('リンク元を含む実ファイルをMacのゴミ箱へ移動します。よろしいですか？')) return;
    api('/albums/delete', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ albumIds: [album.id], contentDisposal: disposal })
    }).then(function (response) { return response.json(); }).then(function (result) {
        if (!result.deletedAlbumIDs || result.deletedAlbumIDs.indexOf(album.id) < 0) {
            var failures = result.systemTrashResult && result.systemTrashResult.failures;
            toast(failures && failures.length ? failures.length + ' 件を移動できなかったためアルバムを残しました' : 'アルバムを削除できませんでした');
            return;
        }
        closeAlbum();
        history.replaceState({ view: 'tab', tab: 'albums' }, '', '#albums');
        toast('アルバムを削除しました');
        return reloadAlbumList();
    }).catch(function (e) {
        if (!(e instanceof AuthError)) failToast(e, 'アルバムを削除できませんでした');
    });
}

function filterAlbums() {
    if (state.currentAlbum) return;
    var q = elInput('global-search').value.trim().toLowerCase();
    var cards = /** @type {NodeListOf<HTMLElement>} */ (el('albums-list').querySelectorAll('.album-card'));
    for (var i = 0; i < cards.length; i++) {
        cards[i].classList.toggle('hidden', !!q && /** @type {string} */ (cards[i].dataset.name).indexOf(q) < 0);
    }
}

/**
 * @param {string} albumId
 * @param {boolean} [push]
 */
function openAlbum(albumId, push) {
    var album = null;
    for (var i = 0; i < state.albums.length; i++) if (state.albums[i].id === albumId) album = state.albums[i];
    if (!album && isVirtualAlbumID(albumId)) {
        for (var k = 0; k < VIRTUAL_ALBUMS.length; k++) {
            if (VIRTUAL_ALBUMS[k].id === albumId) album = VIRTUAL_ALBUMS[k];
        }
    }
    var go = album ? Promise.resolve(album) : loadAlbums(true).then(function (list) {
        for (var j = 0; j < list.length; j++) if (list[j].id === albumId) return list[j];
        return null;
    });

    return go.then(function (a) {
        if (!a) { toast('アルバムが見つかりません'); return; }
        state.currentAlbum = a;
        el('albums-list').classList.add('hidden');
        el('album-detail').classList.remove('hidden');
        el('detail-title').textContent = a.name;
        el('media-grid').className = 'media-grid ' + (a.type === 'photo' ? 'ratio-square' : 'ratio-video');
        el('media-grid').innerHTML = '<div class="state-box" style="grid-column:1/-1"><div class="spinner"></div><div>読み込み中...</div></div>';
        el('detail-count').textContent = '';
        exitSelectMode();
        var virtualAlbum = isVirtualAlbumID(a.id);
        var trashAlbum = a.id === 'TRASH';
        // ゴミ箱だけは復元・完全削除のため選択できます。その他の仮想アルバムは読み取り専用です。
        el('select-btn').classList.toggle('hidden', virtualAlbum && !trashAlbum);
        el('upload-btn').classList.toggle('hidden', virtualAlbum);
        el('rename-album-btn').classList.toggle('hidden', virtualAlbum || isSystemAlbum(a));
        el('delete-album-btn').classList.toggle('hidden', virtualAlbum || isSystemAlbum(a));
        el('empty-trash-btn').classList.toggle('hidden', !trashAlbum);
        el('empty-trash-system-btn').classList.toggle('hidden', !trashAlbum);
        el('album-shorts-btn').classList.toggle('hidden', trashAlbum);
        el('bulk-restore').classList.toggle('hidden', !trashAlbum);
        el('bulk-trash').classList.toggle('hidden', trashAlbum);
        el('bulk-move').classList.toggle('hidden', trashAlbum);
        el('bulk-fav').classList.toggle('hidden', trashAlbum);
        if (push !== false) history.pushState({ view: 'album', id: a.id }, '', '#album/' + a.id);
        if (isVirtualAlbumID(a.id)) return virtualAlbumContents(a.id);
        return api('/albums/' + encodeURIComponent(a.id) + '/videos').then(function (r) { return r.json(); });
    }).then(function (list) {
        if (!list) return;
        state.albumRaw = list;
        renderAlbumGrid();
    }).catch(function (e) {
        if (e instanceof AuthError) return;
        showLoadFailure(el('media-grid'), e, true);
    });
}

function closeAlbum() {
    state.currentAlbum = null;
    state.albumRaw = [];
    state.albumFiltered = [];
    el('album-detail').classList.add('hidden');
    el('albums-list').classList.remove('hidden');
    filterAlbums();
}

var ALBUM_CHUNK = 24;
var FAV_ICON = '<div class="fav-badge"><svg viewBox="0 0 24 24"><path d="M12 21S3.5 14.6 3.5 9.2A4.7 4.7 0 0 1 12 6.3a4.7 4.7 0 0 1 8.5 2.9C20.5 14.6 12 21 12 21"/></svg></div>';
var CHECK_ICON = '<div class="sel-check"><svg viewBox="0 0 24 24"><path d="M9 16.2 4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4z"/></svg></div>';

/**
 * @param {string | null | undefined} iso
 */
function timeValue(iso) { var t = new Date(/** @type {string} */ (iso)).getTime(); return isFinite(t) ? t : 0; }

function renderAlbumGrid() {
    var q = elInput('global-search').value.trim().toLowerCase();
    var order = elSelect('sort-select').value;
    var list = state.albumRaw.filter(function (v) { return !q || v.filename.toLowerCase().indexOf(q) >= 0; });
    var shot = function (/** @type {MediaItem} */ v) { return timeValue(v.creationDate || v.importDate); };
    // 履歴とお気に入りは「記録した順」そのものが意味を持つので並べ替えない
    if (!isVirtualAlbumID(state.currentAlbum ? state.currentAlbum.id : '')) {
        list.sort(function (a, b) {
            switch (order) {
                case 'importAsc': return timeValue(a.importDate) - timeValue(b.importDate);
                case 'creationDesc': return shot(b) - shot(a);
                case 'creationAsc': return shot(a) - shot(b);
                case 'durationDesc': return (b.duration || 0) - (a.duration || 0);
                case 'durationAsc': return (a.duration || 0) - (b.duration || 0);
                case 'nameAsc': return a.filename.localeCompare(b.filename, 'ja');
                case 'sizeDesc': return (b.fileSize || 0) - (a.fileSize || 0);
                case 'sizeAsc': return (a.fileSize || 0) - (b.fileSize || 0);
                case 'modifiedDesc': return timeValue(b.modificationDate) - timeValue(a.modificationDate);
                case 'modifiedAsc': return timeValue(a.modificationDate) - timeValue(b.modificationDate);
                case 'lastOpenedDesc': return timeValue(b.accessDate) - timeValue(a.accessDate);
                default: return timeValue(b.importDate) - timeValue(a.importDate);
            }
        });
    }
    state.albumFiltered = list;
    el('detail-count').textContent = list.length + ' 件';
    elSelect('sort-select').classList.toggle('hidden', isVirtualAlbumID(state.currentAlbum ? state.currentAlbum.id : ''));

    state.albumRendered = 0;
    el('media-grid').textContent = '';
    if (!list.length) {
        el('media-grid').innerHTML = '<div class="state-box" style="grid-column:1/-1">メディアがありません</div>';
        return;
    }
    renderAlbumChunk();
}

/// 数千件のアルバムでも固まらないよう、24件ずつ足していく
function renderAlbumChunk() {
    var list = state.albumFiltered;
    if (state.albumRendered >= list.length) return;
    var end = Math.min(state.albumRendered + ALBUM_CHUNK, list.length);
    var html = '';
    for (var i = state.albumRendered; i < end; i++) {
        var v = list[i];
        var photo = isPhoto(v);
        var badge = photo ? '<div class="badge-photo chip-on-media">写真</div>'
            : (v.duration > 0 ? '<div class="badge-dur chip-on-media">' + formatDur(v.duration) + '</div>' : '');
        var sel = state.selected.indexOf(v.id) >= 0;
        html += '<div class="media-card' + (sel ? ' selected' : '') + '" role="button" tabindex="0"' +
                ' data-action="play-album" data-index="' + i + '" data-id="' + esc(v.id) + '">' +
            '<div class="media-thumb" data-watch-id="' + esc(v.id) + '">' +
                imgTag(thumbURL(v.id, !photo), '') + badge +
                (isFavorite(v.id) ? FAV_ICON : '') +
                (state.selectMode ? CHECK_ICON : '') + watchedBarHTML(v) + '</div>' +
            '<div class="media-name" title="' + esc(v.filename) + '">' + esc(cleanTitle(v.filename)) + '</div></div>';
    }
    el('media-grid').insertAdjacentHTML('beforeend', html);
    state.albumRendered = end;
}

var albumObserver = new IntersectionObserver(function (entries) {
    if (entries[0].isIntersecting && state.currentAlbum) renderAlbumChunk();
}, { rootMargin: '800px' });

// ======================= 複数選択 =======================
function enterSelectMode() {
    state.selectMode = true;
    state.selected = [];
    el('bulk-bar').classList.remove('hidden');
    el('select-btn').classList.add('on');
    updateBulkBar();
    renderAlbumGrid();
}
function exitSelectMode() {
    state.selectMode = false;
    state.selected = [];
    el('bulk-bar').classList.add('hidden');
    el('select-btn').classList.remove('on');
}
function updateBulkBar() { el('bulk-count').textContent = state.selected.length + ' 件'; }

/**
 * @param {string} id
 * @param {HTMLElement} card
 */
function toggleSelected(id, card) {
    var i = state.selected.indexOf(id);
    if (i >= 0) state.selected.splice(i, 1); else state.selected.push(id);
    if (card) card.classList.toggle('selected', state.selected.indexOf(id) >= 0);
    updateBulkBar();
}

/// 選択したものをまとめて処理する。mode は standard / complete / systemTrash。
/**
 * @param {string} mode
 */
function bulkRemove(mode) {
    if (!state.selected.length) return;
    var ids = state.selected.slice();
    var path, body;
    var affectsLibrary = mode !== 'standard';
    if (mode === 'complete') {
        if (!confirm(ids.length + ' 件をMacから完全に削除します。元に戻せません。よろしいですか？')) return;
        path = '/deleteVideosCompletely';
        body = { videoIds: ids };
    } else if (mode === 'systemTrash') {
        if (!confirm(ids.length + ' 件の実ファイルをMacのゴミ箱へ移動します。リンク元のファイルも対象です。よろしいですか？')) return;
        path = '/moveVideosToSystemTrash';
        body = { videoIds: ids };
    } else {
        // 一括操作はアルバム詳細でしか出せないので、外す先は常に「いま開いているアルバム」。
        // それが ALL VIDEOS / ALL PHOTOS ならサーバー側でゴミ箱行きになる。
        var a = /** @type {AlbumInfo} */ (state.currentAlbum);
        if (!a) { toast('アルバムが選ばれていません'); return; }
        var custom = a.name !== 'ALL VIDEOS' && a.name !== 'ALL PHOTOS';
        affectsLibrary = !custom;
        var albumId = a.id;
        if (!custom && !confirm(ids.length + ' 件をゴミ箱へ移動します。（Macのアプリから元に戻せます）')) return;
        path = '/deleteVideos';
        body = { videoIds: ids, albumId: albumId };
    }
    api(path, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body)
    }).then(function (response) {
        if (mode === 'systemTrash') return response.json();
        return { movedVideoIDs: ids, failures: /** @type {unknown[]} */ ([]) };
    }).then(function (result) {
        var removedIDs = mode === 'systemTrash' ? result.movedVideoIDs : ids;
        if (result.failures && result.failures.length) {
            toast(removedIDs.length + ' 件を移動，' + result.failures.length + ' 件は失敗しました');
        } else {
            toast(removedIDs.length + ' 件を処理しました');
        }
        var drop = function (/** @type {Array<{ id: string }>} */ arr) {
            for (var i = arr.length - 1; i >= 0; i--) if (removedIDs.indexOf(arr[i].id) >= 0) arr.splice(i, 1);
        };
        drop(state.albumRaw);
        if (affectsLibrary) {
            drop(state.allVideos); drop(state.allPhotos); drop(state.homeAll); drop(state.homeFiltered);
            drop(state.shortsPool); drop(state.trash); drop(state.queue);
            state.allVideosAt = 0; state.allPhotosAt = 0; state.trashAt = Date.now();
            saveQueue();
        }
        refreshVirtualCounts();
        exitSelectMode();
        renderAlbumGrid();
    }).catch(function (e) {
        if (!(e instanceof AuthError)) failToast(e, '操作に失敗しました');
    });
}

function restoreSelectedFromTrash() {
    if (!state.selected.length) return;
    var ids = state.selected.slice();
    api('/trash/restore', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ videoIds: ids })
    }).then(function () {
        state.trash = state.trash.filter(function (item) { return ids.indexOf(item.id) < 0; });
        state.trashAt = Date.now();
        state.albumRaw = state.trash.slice();
        exitSelectMode();
        renderAlbumGrid();
        refreshVirtualCounts();
        state.allVideosAt = 0;
        state.allPhotosAt = 0;
        toast(ids.length + ' 件を復元しました');
    }).catch(function (e) {
        if (!(e instanceof AuthError)) failToast(e, '復元に失敗しました');
    });
}

function emptyTrash() {
    if (!state.trash.length) return;
    if (!confirm('ゴミ箱の ' + state.trash.length + ' 件を完全に削除します。元に戻せません。よろしいですか？')) return;
    api('/trash', { method: 'DELETE' }).then(function () {
        state.trash = [];
        state.trashAt = Date.now();
        state.albumRaw = [];
        renderAlbumGrid();
        refreshVirtualCounts();
        toast('ゴミ箱を空にしました');
    }).catch(function (e) {
        if (!(e instanceof AuthError)) failToast(e, 'ゴミ箱を空にできませんでした');
    });
}

function emptyTrashToSystemTrash() {
    if (!state.trash.length) return;
    var ids = state.trash.map(function (item) { return item.id; });
    if (!confirm('ゴミ箱の ' + ids.length + ' 件の実ファイルをMacのゴミ箱へ移動します。リンク元のファイルも対象です。よろしいですか？')) return;
    api('/moveVideosToSystemTrash', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ videoIds: ids })
    }).then(function (response) { return response.json(); }).then(function (result) {
        var movedIDs = result.movedVideoIDs || [];
        state.trash = state.trash.filter(function (item) { return movedIDs.indexOf(item.id) < 0; });
        state.albumRaw = state.trash.slice();
        state.trashAt = Date.now();
        renderAlbumGrid();
        refreshVirtualCounts();
        if (result.failures && result.failures.length) {
            toast(movedIDs.length + ' 件を移動，' + result.failures.length + ' 件は失敗しました');
        } else {
            toast(movedIDs.length + ' 件をMacのゴミ箱へ移動しました');
        }
    }).catch(function (e) {
        if (!(e instanceof AuthError)) failToast(e, 'Macのゴミ箱へ移動できませんでした');
    });
}

/// 選択したメディアを別アルバムへ。
/// サーバー側は「ALL VIDEOS / ALL PHOTOS が移動元なら所属を外さない」ので、そこからは実質「追加」になる。
function bulkMove() {
    if (!state.selected.length) return;
    var a = /** @type {AlbumInfo} */ (state.currentAlbum);
    if (!a) return;
    var ids = state.selected.slice();
    var fromLibrary = a.name === 'ALL VIDEOS' || a.name === 'ALL PHOTOS';
    openAlbumPicker(fromLibrary ? 'どのアルバムに追加しますか' : 'どこへ移動しますか', a.id, function (/** @type {AlbumInfo} */ target) {
        closeAlbumPicker();
        api('/move', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ videoIds: ids, sourceAlbumId: a.id, targetAlbumId: target.id })
        }).then(function () {
            toast(ids.length + ' 件を「' + target.name + '」へ' + (fromLibrary ? '追加' : '移動') + 'しました');
            state.allVideosAt = 0; state.allPhotosAt = 0;
            exitSelectMode();
            return reloadAlbumList().then(function () { return openAlbum(a.id, false); });
        }).catch(function (e) {
            if (!(e instanceof AuthError)) failToast(e, '移動に失敗しました');
        });
    });
}

// ======================= アップロード =======================
var ALLOWED_EXT = ['mp4', 'mov', 'm4v', 'avi', 'jpg', 'jpeg', 'png', 'heic', 'webp', 'gif', 'tiff'];
/** @type {XMLHttpRequest | null} */
var uploadXHR = null;
var uploadAborted = false;

/**
 * @param {string} name
 */
function extensionOf(name) {
    var m = /\.([^.]+)$/.exec(name || '');
    return m ? m[1].toLowerCase() : '';
}

/// サーバーは上限を超えるアップロードを断るので、
/// 上限を超えるものは送る前に弾く（/server/status が上限を教えてくれる）。
function ensureUploadLimit() {
    if (state.maxUploadBytes) return Promise.resolve(state.maxUploadBytes);
    return api('/server/status').then(function (r) { return r.json(); }).then(function (s) {
        state.maxUploadBytes = s.maxUploadBytes || 0;
        return state.maxUploadBytes;
    }).catch(function () { return 0; });
}

/**
 * @param {File} file
 * @param {string} albumId
 * @param {function(number): void} onProgress
 */
function uploadOne(file, albumId, onProgress) {
    return new Promise(function (/** @type {(value?: unknown) => void} */ resolve, reject) {
        var xhr = new XMLHttpRequest();
        uploadXHR = xhr;
        xhr.open('POST', '/upload');
        xhr.setRequestHeader('Content-Type', 'application/octet-stream');
        // ヘッダにそのまま日本語は載せられないので、パーセントエンコードして渡す
        xhr.setRequestHeader('X-Filename', encodeURIComponent(file.name));
        if (albumId) xhr.setRequestHeader('X-Album-ID', albumId);
        xhr.upload.onprogress = function (e) {
            if (e.lengthComputable) onProgress(e.loaded / e.total);
        };
        xhr.onload = function () {
            uploadXHR = null;
            if (xhr.status === 401) { showLogin(true); reject(new AuthError()); return; }
            if (xhr.status >= 200 && xhr.status < 300) { resolve(); return; }
            reject(new Error(xhr.status === 413 ? 'サーバーの上限を超えています' : ('エラー ' + xhr.status)));
        };
        xhr.onerror = function () { uploadXHR = null; reject(new Error('通信エラー')); };
        xhr.onabort = function () { uploadXHR = null; reject(new Error('中止しました')); };
        xhr.send(file);
    });
}

/**
 * @param {FileList} fileList
 */
function startUpload(fileList) {
    var album = /** @type {AlbumInfo} */ (state.currentAlbum);
    if (!album || isVirtualAlbumID(album.id)) { toast('アップロード先のアルバムを開いてください'); return; }

    var files = Array.prototype.slice.call(fileList);
    if (!files.length) return;

    ensureUploadLimit().then(function (limit) {
        /** @type {File[]} */
        var queue = [];
        /** @type {string[]} */
        var skipped = [];
        for (var i = 0; i < files.length; i++) {
            if (ALLOWED_EXT.indexOf(extensionOf(files[i].name)) < 0) { skipped.push(files[i].name + '（形式）'); continue; }
            if (limit && files[i].size > limit) { skipped.push(files[i].name + '（サイズ）'); continue; }
            queue.push(files[i]);
        }
        if (skipped.length) toast(skipped.length + ' 件を除外しました: ' + skipped[0]);
        if (!queue.length) return;

        uploadAborted = false;
        el('upload-bar').classList.remove('hidden');
        var done = 0, failed = 0;

        /** @returns {Promise<void>} */
        var step = function () {
            if (uploadAborted || done + failed >= queue.length) return Promise.resolve();
            var file = queue[done + failed];
            el('upload-text').textContent =
                (done + failed + 1) + ' / ' + queue.length + '　' + file.name + '（' + formatBytes(file.size) + '）';
            el('upload-fill').style.width = '0%';
            return uploadOne(file, album.id, function (/** @type {number} */ p) {
                el('upload-fill').style.width = (p * 100).toFixed(1) + '%';
            }).then(function () { done++; }, function (e) {
                if (e instanceof AuthError) { uploadAborted = true; return; }
                failed++;
                toast(file.name + ': ' + e.message);
            }).then(step);
        };

        return step().then(function () {
            el('upload-bar').classList.add('hidden');
            el('upload-fill').style.width = '0%';
            if (!done) return;
            toast(done + ' 件をアップロードしました' + (failed ? '（' + failed + ' 件失敗）' : ''));
            state.allVideosAt = 0; state.allPhotosAt = 0;
            // サーバーは取り込みを非同期で走らせて即 OK を返すので、少し待ってから読み直す
            setTimeout(function () {
                reloadAlbumList().then(function () { openAlbum(album.id, false); });
            }, 1800);
        });
    });
}

function bulkFavorite() {
    if (!state.selected.length) return;
    // 1つでも未登録があれば「全部つける」、すでに全部ついていれば「全部外す」
    var turnOn = false;
    for (var i = 0; i < state.selected.length; i++) {
        if (!isFavorite(state.selected[i])) { turnOn = true; break; }
    }
    for (var j = 0; j < state.selected.length; j++) {
        if (isFavorite(state.selected[j]) !== turnOn) toggleFavorite(state.selected[j]);
    }
    toast(turnOn ? 'お気に入りに追加しました' : 'お気に入りから外しました');
    renderAlbumGrid();
}

// ======================= 再生（ウォッチ画面） =======================
/**
 * @param {string | null} origin
 */
function playlistFor(origin) {
    if (origin === 'album') return state.albumFiltered;
    if (origin === 'shorts') return state.shortsPool;
    if (origin === 'continue') return state.continueList;
    if (origin === 'queue') return state.queue;
    return state.homeFiltered;
}

/** @type {ReturnType<typeof setTimeout> | null} */
var conversionTimer = null;

/// 再生リストの現在行に出す状態ラベル。再生エラー中は「再生中」と出さない。
/// 写真を開いている間は再生リスト自体が CSS で隠れる（.mode-photo .watch-side）ので、写真用の文言は持たない。
function nowPlayingLabelText() {
    return state.playbackFailed ? '再生できません' : '再生中';
}

/// エラー状態の切り替え。状態は state.playbackFailed だけが持つ。
/// 描画済みの現在行ラベルの文言だけを差し替える（リスト全体を作り直すとサムネが再取得され、スクロールも戻されるため）。
/**
 * @param {boolean} failed
 */
function setPlaybackFailed(failed) {
    if (state.playbackFailed === failed) return;
    state.playbackFailed = failed;
    var label = document.querySelector('#up-next .un-item.current .playing-label');
    if (label) label.textContent = nowPlayingLabelText();
}

function hidePlaybackError() {
    if (conversionTimer) { clearTimeout(conversionTimer); conversionTimer = null; }
    el('playback-error').classList.add('hidden');
    el('playback-error-progress').textContent = '';
    elButton('convert-btn').disabled = false;
    setPlaybackFailed(false);
}

/// 再生ステージの旧メディア要素を破棄する。先に DOM から外すので、src を消した際に発火する error は
/// リスナー側の isConnected 判定で確実に捨てられる（同期・非同期のどちらで発火しても）。
/**
 * @param {HTMLMediaElement} node
 */
function disposeMediaElement(node) {
    node.remove();
    if (node.tagName === 'VIDEO') { node.pause(); node.removeAttribute('src'); node.load(); }
}

/**
 * @param {MediaItem} media
 * @param {HTMLVideoElement} video
 */
function showPlaybackError(media, video) {
    var extension = extensionOf(media.filename).toUpperCase();
    var code = video && video.error ? video.error.code : 0;
    var detail = code === 2
        ? 'ネットワークまたはファイル読み込みでエラーが発生しました。'
        : 'このブラウザは' + (extension ? extension + 'の' : '') + '映像形式またはコーデックを再生できません。';
    el('playback-error-title').textContent = '「' + cleanTitle(media.filename) + '」を再生できませんでした';
    el('playback-error-message').textContent = detail + (canFallBackToHLS()
        ? ' 変換して再生すると、サーバーがその場で変換しながら配信します（ほかの端末の再生には影響しません）。'
        : ' 1080pへ変換すると再生できる可能性があります。変換用プロキシはサーバー全体で1本だけ保持されるため、ほかの端末が利用中のプロキシは置き換わります。');
    el('playback-error-progress').textContent = '';
    elButton('convert-btn').textContent = canFallBackToHLS() ? '変換して再生' : '1080pへ変換して再生';
    el('playback-error').classList.remove('hidden');
    setPlaybackFailed(true);
}

/// 再生できなかったとき、1080p プロキシの代わりにオンデマンド HLS へ切り替えられるか。
/// プロキシはサーバー全体で 1 本しか持てないが、HLS は動画ごとに作るので、ほかの端末のプロキシを壊さない。
function canFallBackToHLS() {
    return supportsNativeHLS() && state.quality !== 'hls';
}

function prepareCurrentMedia() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media || isPhoto(media)) return;
    if (canFallBackToHLS()) {
        elSelect('quality-select').value = 'hls';
        changeQuality('hls');
        return;
    }
    var button = elButton('convert-btn');
    button.disabled = true;
    el('playback-error-progress').textContent = '変換を開始しています…';

    /**
     * @param {boolean} [retry]
     */
    function poll(retry) {
        var path = '/video/' + encodeURIComponent(media.id) + '/prepare?q=1080p' + (retry ? '&retry=true' : '');
        api(path).then(function (response) { return response.json(); }).then(function (result) {
            if (result.state === 'ready') {
                conversionTimer = null;
                state.quality = '1080p';
                elSelect('quality-select').value = '1080p';
                hidePlaybackError();
                changeQuality('1080p');
                toast('変換が完了しました');
                return;
            }
            if (result.state === 'failed') {
                conversionTimer = null;
                button.disabled = false;
                el('playback-error-progress').textContent = '変換できませんでした: ' + (result.message || 'ファイル形式が変換機能に対応していません');
                return;
            }
            var percent = Math.max(0, Math.min(100, Math.round((result.progress || 0) * 100)));
            el('playback-error-progress').textContent = '変換中… ' + percent + '%';
            conversionTimer = setTimeout(function () { poll(false); }, 1000);
        }).catch(function (error) {
            conversionTimer = null;
            button.disabled = false;
            if (!(error instanceof AuthError)) el('playback-error-progress').textContent = '変換状態を取得できませんでした';
        });
    }

    poll(true);
}

/**
 * @param {string | null} origin
 * @param {number} index
 * @param {boolean} [push]
 */
function openMedia(origin, index, push) {
    var list = playlistFor(origin);
    if (!list.length) return;
    if (index < 0) index = 0;
    if (index >= list.length) index = list.length - 1;
    var media = list[index];
    var modal = el('player-modal');
    state.playerOrigin = origin;
    state.playerIndex = index;
    state.isPlayerMini = false;
    modal.classList.remove('mini');
    hidePlaybackError();

    clearPreview();
    pauseShorts();

    var photo = isPhoto(media);
    modal.classList.toggle('mode-photo', photo);
    modal.classList.add('open');
    document.body.style.overflow = 'hidden';

    var stage = el('stage');
    var old = stage.querySelector('#main-media');
    if (old) disposeMediaElement(/** @type {HTMLMediaElement} */ (old));

    el('watch-title').textContent = cleanTitle(media.filename);
    el('watch-title').title = media.filename;
    el('watch-sub').textContent = albumNameOf(media) + ' • ' + timeAgo(media.importDate) +
        (photo ? '' : ' • ' + formatDur(media.duration));
    elSelect('quality-select').classList.toggle('hidden', photo);
    el('watch-shorts').classList.toggle('hidden', photo);
    el('mac-play-btn').classList.toggle('hidden', photo);
    el('manga-toggle').classList.toggle('hidden', !photo);
    el('stage-mini').classList.toggle('hidden', photo);
    updateMangaButton();

    if (photo) {
        var img = document.createElement('img');
        img.id = 'main-media';
        img.src = mediaURL(media.id);
        img.addEventListener('click', function (e) {
            var w = this.clientWidth || 1;
            var x = e.offsetX;
            if (x < w * 0.3) navMedia(-1);
            else if (x > w * 0.7) navMedia(1);
        });
        stage.appendChild(img);
    } else {
        var video = document.createElement('video');
        video.id = 'main-media';
        video.controls = true;
        video.playsInline = true;
        video.src = mediaURL(media.id, state.quality);
        applyPlaybackToVideo(video);
        attachSubtitle(video, media);
        var saved = resumeSecondsFor(media);
        video.addEventListener('loadedmetadata', function () {
            // メタデータ読み込みで速度が既定に戻る実装があるので入れ直す
            applyPlaybackToVideo(video);
            if (saved > 2 && (!video.duration || saved < video.duration - 5)) video.currentTime = saved;
        }, { once: true });
        video.addEventListener('canplay', hidePlaybackError, { once: true });
        video.addEventListener('error', function () {
            // 切り替え・閉じる際に破棄した旧 video が遅れて error を発火しても、今の動画の表示に波及させない
            if (!video.isConnected) return;
            showPlaybackError(media, video);
            if (video.error && video.error.code === 2) verifyConnection();   // 接続が切れていれば，バナーと自動再接続へ
        });
        video.addEventListener('timeupdate', function () {
            if (video.currentTime > 2) setProgress(media.id, video.currentTime);
            updateActiveChapter(video.currentTime);
        });
        // 音量と速度はネイティブのコントロールからも変わるので、そこから拾って覚える
        video.addEventListener('volumechange', function () {
            state.playback.volume = video.volume;
            state.playback.muted = video.muted;
            savePlayback();
        });
        video.addEventListener('ratechange', function () {
            if (video.playbackRate <= 0) return;
            state.playback.rate = video.playbackRate;
            elSelect('rate-select').value = String(video.playbackRate);
            savePlayback();
        });
        video.addEventListener('ended', function () { handleEnded(media, video); });
        stage.appendChild(video);
        video.play().catch(function () {});
    }

    recordHistory(media.id);
    if (state.playedStack[state.playedStack.length - 1] !== index) state.playedStack.push(index);
    if (state.playedStack.length > 200) state.playedStack.shift();

    renderChapters(media);
    updateRemovalButtons();
    updateFavButton();
    updatePlaybackButtons();
    el('pip-btn').classList.toggle('hidden', photo || !document.pictureInPictureEnabled);
    el('playback-actions').classList.toggle('hidden', photo);
    renderUpNext();
    if (push !== false) {
        history.pushState({ view: 'player', origin: origin, index: index, tab: state.tab }, '', '#watch/' + media.id);
    }
}

/// 動画を10等分した地点のサムネを並べる。押すとその時間へ飛ぶ。
/**
 * @param {MediaItem} media
 */
function renderChapters(media) {
    var strip = el('chapters');
    state.chapterToken++;
    state.chapterTimes = [];
    strip.textContent = '';

    // 写真と、区切っても意味がない短い動画では出さない。
    // サーバーのサムネ名は秒を切り捨てた整数なので、刻みが1秒未満だと同じ絵が並んでしまう。
    if (isPhoto(media) || !(media.duration > CHAPTER_MIN_DURATION)) {
        strip.classList.add('hidden');
        return;
    }
    strip.classList.remove('hidden');

    var html = '';
    for (var i = 0; i < CHAPTER_COUNT; i++) {
        // 先頭は真っ黒なことが多いので少しだけ後ろの絵を使う（飛び先も同じ位置）
        var t = Math.floor(media.duration * (i === 0 ? 0.01 : i / CHAPTER_COUNT));
        state.chapterTimes.push(t);
        html += '<button class="chapter" data-action="seek" data-time="' + t + '" title="' + formatDur(t) + ' へ移動">' +
            '<span class="chapter-thumb"><img alt="" decoding="async" data-src="' +
                esc(thumbURL(media.id, true) + '&time=' + t) + '"></span>' +
            '<span class="chapter-time">' + formatDur(t) + '</span></button>';
    }
    strip.innerHTML = html;
    loadChaptersInOrder(strip, state.chapterToken);
    updateActiveChapter(0);
}

/// 10枚を一斉に要求すると、サーバーのフレーム抽出と接続数を動画本体の読み込みと奪い合う。
/// 2本ずつ順番に読ませて、再生を妨げないようにする。
/**
 * @param {HTMLElement} strip
 * @param {number} token
 */
function loadChaptersInOrder(strip, token) {
    var imgs = Array.prototype.slice.call(strip.querySelectorAll('img[data-src]'));
    var cursor = 0;
    function startNext() {
        if (token !== state.chapterToken) return;   // 別の動画に切り替わったら打ち切る
        if (cursor >= imgs.length) return;
        var img = imgs[cursor++];
        var url = img.getAttribute('data-src');
        img.removeAttribute('data-src');
        var advanced = false;
        var advance = function () { if (!advanced) { advanced = true; startNext(); } };
        img.onload = function () { window.thumbLoaded(img); advance(); };
        img.onerror = function () { window.thumbFailed(img); advance(); };
        img.src = url;
    }
    startNext();
    startNext();
}

/**
 * @param {number} currentTime
 */
function updateActiveChapter(currentTime) {
    var times = state.chapterTimes;
    if (!times.length) return;
    var active = 0;
    for (var i = 0; i < times.length; i++) {
        if (currentTime >= times[i]) active = i;
    }
    var nodes = el('chapters').children;
    for (var j = 0; j < nodes.length; j++) {
        nodes[j].classList.toggle('active', j === active);
    }
}

/**
 * @param {number} seconds
 */
function seekTo(seconds) {
    var video = /** @type {HTMLVideoElement} */ (document.querySelector('#main-media'));
    if (!video || video.tagName !== 'VIDEO') return;
    video.currentTime = seconds;
    updateActiveChapter(seconds);
    video.play().catch(function () {});
}

function renderUpNext() {
    var list = playlistFor(state.playerOrigin);
    var side = el('up-next');
    var html = '';
    if (state.queue.length && state.playerOrigin !== 'queue') {
        html += '<div class="side-head">次に再生（' + state.queue.length + ' 件）</div>';
        for (var q = 0; q < state.queue.length; q++) {
            var queued = state.queue[q];
            html += '<div class="un-item" role="button" tabindex="0" data-action="play-queue" data-index="' + q + '">' +
                '<div class="un-thumb">' + imgTag(thumbURL(queued.id, !isPhoto(queued)), '') + '</div>' +
                '<div class="un-info"><div class="un-title">' + esc(cleanTitle(queued.filename)) + '</div>' +
                '<div class="un-meta">キュー</div></div></div>';
        }
    }
    html += '<div class="side-head">再生リスト（' + list.length + ' 件）</div>';
    // 長大なライブラリでも重くならないよう、現在位置の前後だけを出す
    var from = Math.max(0, state.playerIndex - 5);
    var to = Math.min(list.length, from + 60);
    for (var i = from; i < to; i++) {
        var v = list[i];
        var photo = isPhoto(v);
        var badge = photo ? '' : (v.duration > 0 ? '<div class="badge-dur chip-on-media">' + formatDur(v.duration) + '</div>' : '');
        var isCurrent = i === state.playerIndex;
        html += '<div class="un-item' + (isCurrent ? ' current' : '') + '"' + (isCurrent ? ' aria-current="true"' : '') + ' role="button" tabindex="0" data-action="play-index" data-index="' + i + '">' +
            '<div class="un-thumb" data-watch-id="' + esc(v.id) + '">' +
                imgTag(thumbURL(v.id, !photo), '') + badge + watchedBarHTML(v) + '</div>' +
            '<div class="un-info"><div class="un-title">' + esc(cleanTitle(v.filename)) + '</div>' +
            '<div class="un-meta">' + (isCurrent ? '<span class="playing-label">' + nowPlayingLabelText() + '</span> • ' : '') + (photo ? '写真' : '動画') + ' • ' + esc(albumNameOf(v)) + '</div></div></div>';
    }
    side.innerHTML = html;
    var cur = side.querySelector('.un-item.current');
    if (cur) cur.scrollIntoView({ block: 'nearest' });
}

/// 次に再生する番号。末尾でリピートしないなら null（＝そこで止まる）。
/**
 * @param {number} i
 */
function nextIndexFor(i) {
    var list = playlistFor(state.playerOrigin);
    if (!list.length) return null;
    if (state.playback.shuffle && list.length > 1) {
        var j;
        do { j = Math.floor(Math.random() * list.length); } while (j === i);
        return j;
    }
    if (i + 1 < list.length) return i + 1;
    return state.playback.repeat === 'all' ? 0 : null;
}

/**
 * @param {number} i
 */
function prevIndexFor(i) {
    var list = playlistFor(state.playerOrigin);
    if (!list.length) return null;
    // シャッフル中は「実際に見てきた順」を辿らないと戻る先がランダムになってしまう
    if (state.playback.shuffle && state.playedStack.length > 1) {
        state.playedStack.pop();
        return state.playedStack[state.playedStack.length - 1];
    }
    if (i - 1 >= 0) return i - 1;
    return state.playback.repeat === 'all' ? list.length - 1 : null;
}

/**
 * @param {number} dir
 */
function navMedia(dir) {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    // 写真はシャッフル・リピートの対象外。順送りのみ（漫画モードでは左右反転）。
    if (media && isPhoto(media)) {
        if (state.mangaMode) dir = -dir;
        openMedia(state.playerOrigin, state.playerIndex + dir, false);
        replacePlayerState();
        return;
    }
    var target = dir > 0 ? nextIndexFor(state.playerIndex) : prevIndexFor(state.playerIndex);
    if (target === null) return;
    openMedia(state.playerOrigin, target, false);
    replacePlayerState();
}

function replacePlayerState() {
    history.replaceState({ view: 'player', origin: state.playerOrigin, index: state.playerIndex, tab: state.tab }, '', location.hash);
}

/// 再生し終わったときの分岐。ここが「常に次へ行く」を止める入口。
/**
 * @param {MediaItem} media
 * @param {HTMLVideoElement} video
 */
function handleEnded(media, video) {
    clearProgress(media.id);
    if (state.playback.repeat === 'one') {
        video.currentTime = 0;
        video.play().catch(function () {});
        return;
    }
    if (!state.playback.autoplay) return;
    if (state.playerOrigin === 'queue') {
        state.queue.splice(state.playerIndex, 1);
        saveQueue();
        if (state.queue.length) {
            openMedia('queue', Math.min(state.playerIndex, state.queue.length - 1), false);
            replacePlayerState();
        }
        return;
    }
    if (state.queue.length) {
        openMedia('queue', 0, false);
        replacePlayerState();
        return;
    }
    var target = nextIndexFor(state.playerIndex);
    if (target === null) return;
    openMedia(state.playerOrigin, target, false);
    replacePlayerState();
}

/** @type {Object<string, string>} */
var REPEAT_LABEL = { off: 'リピート: なし', one: 'リピート: 1本', all: 'リピート: 全体' };

function updatePlaybackButtons() {
    el('autoplay-btn').classList.toggle('on', state.playback.autoplay);
    el('shuffle-btn').classList.toggle('on', state.playback.shuffle);
    var rp = el('repeat-btn');
    rp.textContent = REPEAT_LABEL[state.playback.repeat] || REPEAT_LABEL.off;
    rp.classList.toggle('on', state.playback.repeat !== 'off');
    elSelect('rate-select').value = String(state.playback.rate);
}

/**
 * @param {HTMLVideoElement} video
 */
function applyPlaybackToVideo(video) {
    video.playbackRate = state.playback.rate;
    video.volume = state.playback.volume;
    video.muted = state.playback.muted;
}

var QUEUE_KEY = 'mms_queue';

function saveQueue() {
    if (state.queue.length > 100) state.queue.length = 100;
    writeJSON(QUEUE_KEY, state.queue);
    if (el('player-modal').classList.contains('open')) renderUpNext();
}

function addCurrentToQueue() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    for (var i = 0; i < state.queue.length; i++) {
        if (state.queue[i].id === media.id) { toast('すでにキューに入っています'); return; }
    }
    state.queue.push(media);
    saveQueue();
    toast('次に再生するキューへ追加しました');
}

function addCurrentToPlaylist() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    var sourceID = libraryAlbumIDFor(media);
    if (!sourceID) { toast('ライブラリアルバムが見つかりません'); return; }
    openAlbumPicker('追加先のプレイリストを選んでください', sourceID, function (/** @type {AlbumInfo} */ target) {
        closeAlbumPicker();
        api('/move', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ videoIds: [media.id], sourceAlbumId: sourceID, targetAlbumId: target.id })
        }).then(function () {
            toast('「' + target.name + '」へ追加しました');
            return reloadAlbumList();
        }).catch(function (error) {
            if (!(error instanceof AuthError)) failToast(error, 'プレイリストへ追加できませんでした');
        });
    }, true);
}

function copyCurrentLink() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    var url = location.origin + location.pathname + '#watch/' + encodeURIComponent(media.id);
    var copied = function () { toast('共有リンクをコピーしました'); };
    if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(url).then(copied).catch(function () { fallbackCopy(url, copied); });
    } else {
        fallbackCopy(url, copied);
    }
}

/**
 * @param {string} value
 * @param {function(): void} done
 */
function fallbackCopy(value, done) {
    var input = document.createElement('textarea');
    input.value = value;
    input.style.position = 'fixed';
    input.style.opacity = '0';
    document.body.appendChild(input);
    input.select();
    try { document.execCommand('copy'); done(); } catch (error) { toast('リンクをコピーできませんでした'); }
    input.remove();
}

function downloadCurrentMedia() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    var anchor = document.createElement('a');
    anchor.href = mediaURL(media.id, 'original');
    anchor.download = media.filename || 'media';
    document.body.appendChild(anchor);
    anchor.click();
    anchor.remove();
}

function minimizePlayer() {
    var modal = el('player-modal');
    var media = /** @type {HTMLVideoElement} */ (modal.querySelector('#main-media'));
    if (!media || media.tagName !== 'VIDEO') return;
    state.isPlayerMini = true;
    modal.classList.add('mini');
    document.body.style.overflow = '';
    history.replaceState({ view: 'tab', tab: state.tab }, '', '#' + state.tab);
}

function expandPlayer() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    state.isPlayerMini = false;
    el('player-modal').classList.remove('mini');
    document.body.style.overflow = 'hidden';
    history.pushState({ view: 'player', origin: state.playerOrigin, index: state.playerIndex, tab: state.tab }, '', '#watch/' + media.id);
}

/**
 * @param {boolean} [useHistory]
 */
function closePlayer(useHistory) {
    var stage = el('stage');
    var media = /** @type {HTMLVideoElement} */ (stage.querySelector('#main-media'));
    hidePlaybackError();
    if (media) disposeMediaElement(media);
    // 閉じたあともサムネ読み込みが走り続けないよう、合図の番号を進めて打ち切る
    state.chapterToken++;
    state.chapterTimes = [];
    el('chapters').textContent = '';
    el('chapters').classList.add('hidden');
    el('player-modal').classList.remove('open');
    el('player-modal').classList.remove('mini');
    state.isPlayerMini = false;
    document.body.style.overflow = '';
    // 一覧は作り直さず、視聴済みバーと「続きを見る」だけ更新する（スクロール位置を保つため）
    refreshCardOverlays();
    if (state.tab === 'continue') renderContinue();
    if (document.fullscreenElement && document.exitFullscreen) document.exitFullscreen().catch(function () {});
    // 「見るのをやめた瞬間」が視聴位置として一番価値が高い。
    // デバウンス待ちの2秒の間に別端末へ移られると取りこぼすので、ここだけは即座に送る。
    pushSync(true);
    if (useHistory !== false) history.back();
}

// 動画の隣にある字幕ファイル（.srt / .vtt。サーバーが WebVTT にして返す）があれば，字幕として付ける。
// 字幕が無い動画（404）や，読めなかった場合は，何もしない（再生には影響しない）。
/**
 * @param {HTMLVideoElement} video
 * @param {MediaItem} media
 */
function attachSubtitle(video, media) {
    fetch('/video/' + encodeURIComponent(media.id) + '/subtitle', { credentials: 'same-origin' })
        .then(function (r) { return r.ok ? r.text() : null; })
        .then(function (vtt) {
            // 取得を待つ間に別の動画へ移っていたら，付けない。
            if (!vtt || !document.contains(video)) return;
            var url = URL.createObjectURL(new Blob([vtt], { type: 'text/vtt' }));
            var track = document.createElement('track');
            track.kind = 'subtitles';
            track.label = '字幕';
            track.srclang = 'ja';
            track.default = true;
            track.addEventListener('load', function () { URL.revokeObjectURL(url); });
            track.addEventListener('error', function () { URL.revokeObjectURL(url); });
            track.src = url;
            video.appendChild(track);
        })
        .catch(function () { /* 字幕は付けられなくても再生は続ける */ });
}

function updateMangaButton() {
    var btn = el('manga-toggle');
    btn.textContent = state.mangaMode ? '漫画モード' : '通常モード';
    btn.style.color = state.mangaMode ? 'var(--text)' : '';
}

/**
 * @param {string} q
 */
function changeQuality(q) {
    state.quality = q;
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    var video = /** @type {HTMLVideoElement} */ (document.querySelector('#main-media'));
    if (!media || isPhoto(media) || !video) return;
    hidePlaybackError();
    var t = video.currentTime, wasPlaying = !video.paused;
    video.src = mediaURL(media.id, q);
    video.addEventListener('loadedmetadata', function () {
        video.currentTime = t;
        if (wasPlaying) video.play().catch(function () {});
    }, { once: true });
}

function updateFavButton() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    var on = isFavorite(media.id);
    var btn = el('fav-btn');
    btn.textContent = on ? 'お気に入り済み' : 'お気に入り';
    btn.classList.toggle('fav-on', on);
}

/**
 * @param {number | null | undefined} n
 */
function formatBytes(n) {
    if (!n || n <= 0) return '—';
    var units = ['B', 'KB', 'MB', 'GB', 'TB'], i = 0, v = n;
    while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
    return (i === 0 ? v : v.toFixed(1)) + ' ' + units[i];
}
/**
 * @param {string | null | undefined} iso
 */
function formatDateTime(iso) {
    if (!iso) return '—';
    var d = new Date(iso);
    if (isNaN(d.getTime())) return '—';
    return d.getFullYear() + '/' + (d.getMonth() + 1) + '/' + d.getDate() + ' ' +
        ('0' + d.getHours()).slice(-2) + ':' + ('0' + d.getMinutes()).slice(-2);
}

function showInfo() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    var node = /** @type {HTMLVideoElement & HTMLImageElement} */ (document.querySelector('#main-media'));
    var dims = '—';
    if (node) {
        if (node.videoWidth) dims = node.videoWidth + ' × ' + node.videoHeight;
        else if (node.naturalWidth) dims = node.naturalWidth + ' × ' + node.naturalHeight;
    }
    var rows = [
        ['ファイル名', media.filename],
        ['種類', isPhoto(media) ? '写真' : '動画'],
        ['解像度', dims],
        ['長さ', isPhoto(media) ? '—' : formatDur(media.duration)],
        ['サイズ', formatBytes(media.fileSize)],
        ['アルバム', albumNameOf(media)],
        ['追加日', formatDateTime(media.importDate)],
        ['撮影日', formatDateTime(media.creationDate)],
        ['更新日', formatDateTime(media.modificationDate)],
        ['最後に開いた日', formatDateTime(media.accessDate)],
        ['視聴位置', isPhoto(media) ? '—' : (formatDur(resumeSecondsFor(media)) + ' / ' + formatDur(media.duration))],
        ['ID', media.id]
    ];
    var html = '';
    for (var i = 0; i < rows.length; i++) {
        html += '<div class="info-row"><div class="info-key">' + esc(rows[i][0]) + '</div>' +
            '<div class="info-val">' + esc(rows[i][1]) + '</div></div>';
    }
    el('info-title').textContent = cleanTitle(media.filename);
    el('info-body').innerHTML = html;
    el('info-modal').classList.add('open');
}

/**
 * @param {MediaItem} media
 */
function libraryAlbumIDFor(media) {
    var want = isPhoto(media) ? 'ALL PHOTOS' : 'ALL VIDEOS';
    for (var i = 0; i < state.albums.length; i++) if (state.albums[i].name === want) return state.albums[i].id;
    return null;
}

/// 通常アルバムを開いているときだけ「そのアルバムから外す」になる。
/// それ以外（ホーム／ALL VIDEOS・ALL PHOTOS）は「ゴミ箱へ」。
/**
 * @param {MediaItem} media
 */
function removalContext(media) {
    var a = /** @type {AlbumInfo} */ (state.currentAlbum);
    if (state.playerOrigin === 'album' && a && a.id === 'TRASH') {
        return { albumId: null, label: 'ゴミ箱にあります', done: '', confirm: null };
    }
    if (state.playerOrigin === 'album' && a && a.name !== 'ALL VIDEOS' && a.name !== 'ALL PHOTOS') {
        return { albumId: a.id, label: 'アルバムから外す', done: '「' + a.name + '」から外しました', confirm: null };
    }
    return {
        albumId: libraryAlbumIDFor(media),
        label: 'ゴミ箱へ',
        done: 'ゴミ箱へ移動しました',
        confirm: 'このメディアをゴミ箱へ移動します。（Macのアプリから元に戻せます）'
    };
}

function updateRemovalButtons() {
    var media = playlistFor(state.playerOrigin)[state.playerIndex];
    if (!media) return;
    var ctx = removalContext(media);
    var btn = el('trash-btn');
    btn.textContent = ctx.label;
    var inTrash = !!(state.playerOrigin === 'album' && state.currentAlbum && state.currentAlbum.id === 'TRASH');
    // ALL VIDEOS / ALL PHOTOS が見つからないときは押しても意味がないので隠す
    btn.classList.toggle('hidden', !ctx.albumId || inTrash);
    el('restore-btn').classList.toggle('hidden', !inTrash);
    el('playlist-btn').classList.toggle('hidden', inTrash);
    el('share-btn').classList.toggle('hidden', inTrash);
}

function restoreCurrentFromTrash() {
    var list = playlistFor(state.playerOrigin);
    var media = list[state.playerIndex];
    if (!media) return;
    api('/trash/restore', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ videoIds: [media.id] })
    }).then(function () {
        var removeFrom = function (/** @type {Array<{ id: string }>} */ items) {
            for (var i = items.length - 1; i >= 0; i--) if (items[i].id === media.id) items.splice(i, 1);
        };
        removeFrom(state.trash);
        removeFrom(state.albumRaw);
        removeFrom(state.albumFiltered);
        state.trashAt = Date.now();
        state.allVideosAt = 0;
        state.allPhotosAt = 0;
        refreshVirtualCounts();
        toast('ゴミ箱から復元しました');
        if (!list.length) { closePlayer(); return; }
        openMedia(state.playerOrigin, Math.min(state.playerIndex, list.length - 1), false);
    }).catch(function (error) {
        if (!(error instanceof AuthError)) failToast(error, '復元に失敗しました');
    });
}

/// mode は standard / complete / systemTrash。
/**
 * @param {string} mode
 */
function removeCurrent(mode) {
    var list = playlistFor(state.playerOrigin);
    var media = list[state.playerIndex];
    if (!media) return;

    /** @type {string} */
    var path;
    var body;
    /** @type {string} */
    var doneMsg;
    var affectsLibrary = mode !== 'standard';
    if (mode === 'complete') {
        if (!confirm('このメディアをMacから完全に削除します。元に戻せません。よろしいですか？')) return;
        path = '/deleteVideosCompletely';
        body = { videoIds: [media.id] };
        doneMsg = '完全に削除しました';
    } else if (mode === 'systemTrash') {
        if (!confirm('このメディアの実ファイルをMacのゴミ箱へ移動します。リンク元のファイルも対象です。よろしいですか？')) return;
        path = '/moveVideosToSystemTrash';
        body = { videoIds: [media.id] };
        doneMsg = '実ファイルをMacのゴミ箱へ移動しました';
    } else {
        var ctx = removalContext(media);
        if (!ctx.albumId) { toast('移動先のアルバムが見つかりません'); return; }
        if (ctx.confirm && !confirm(ctx.confirm)) return;
        path = '/deleteVideos';
        body = { videoIds: [media.id], albumId: ctx.albumId };
        doneMsg = ctx.done;
        affectsLibrary = ctx.label === 'ゴミ箱へ';
    }

    api(path, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body)
    }).then(function (response) {
        if (mode === 'systemTrash') return response.json();
        return { movedVideoIDs: [media.id], failures: /** @type {unknown[]} */ ([]) };
    }).then(function (result) {
        if (mode === 'systemTrash' && result.movedVideoIDs.indexOf(media.id) < 0) {
            var reason = result.failures && result.failures.length ? result.failures[0].reason : '不明なエラー';
            toast('Macのゴミ箱へ移動できませんでした: ' + reason);
            return;
        }
        toast(doneMsg);
        var removeFrom = function (/** @type {Array<{ id: string }>} */ arr) {
            for (var i = arr.length - 1; i >= 0; i--) if (arr[i].id === media.id) arr.splice(i, 1);
        };
        removeFrom(state.albumRaw); removeFrom(state.albumFiltered);
        if (affectsLibrary) {
            removeFrom(state.allVideos); removeFrom(state.allPhotos); removeFrom(state.homeAll); removeFrom(state.homeFiltered);
            removeFrom(state.shortsPool); removeFrom(state.trash); removeFrom(state.queue);
            state.allVideosAt = 0; state.allPhotosAt = 0; state.trashAt = Date.now();
            saveQueue();
        }
        refreshVirtualCounts();
        clearProgress(media.id);
        if (!list.length) { closePlayer(); return; }
        openMedia(state.playerOrigin, Math.min(state.playerIndex, list.length - 1), false);
        if (state.tab === 'home') rerenderHomeFeed();
        if (state.tab === 'continue') renderContinue();
        if (state.currentAlbum) renderAlbumGrid();
    }).catch(function (e) {
        if (!(e instanceof AuthError)) failToast(e, '操作に失敗しました');
    });
}

// ======================= ショート =======================
function ensureShorts() {
    if (state.shortsPool.length) { resumeShorts(); return; }
    el('shorts-state').classList.remove('hidden');
    loadAllVideos(false).then(function (vids) {
        if (!vids.length) {
            el('shorts-state').innerHTML = '<div>再生できる動画がありません</div>';
            return;
        }
        state.shortsPool = shuffle(vids);
        state.shortsSource = 'ALL VIDEOS';
        state.shortsIndex = 0;
        el('shorts-state').classList.add('hidden');
        playShortAt(0);
    }).catch(function (e) {
        if (e instanceof AuthError) return;
        showLoadFailure(el('shorts-state'), e);
    });
}

/**
 * @param {string | null} videoId
 * @param {MediaItem[]} pool
 * @param {string} sourceName
 */
function startShortsWith(videoId, pool, sourceName) {
    var list = pool && pool.length ? pool.filter(function (/** @type {MediaItem} */ v) { return !isPhoto(v); }) : state.shortsPool;
    if (!list.length) { toast('再生できる動画がありません'); return; }
    var start = 0;
    if (videoId) {
        var picked = null, rest = [];
        for (var i = 0; i < list.length; i++) {
            if (list[i].id === videoId && !picked) picked = list[i];
            else rest.push(list[i]);
        }
        list = picked ? [picked].concat(shuffle(rest)) : shuffle(list);
    } else if (pool) {
        list = shuffle(list);
    }
    state.shortsPool = list;
    if (sourceName) state.shortsSource = sourceName;
    state.shortsIndex = start;
    el('shorts-state').classList.add('hidden');
    showTab('shorts');
    playShortAt(start);
}

/**
 * @param {number} i
 */
function playShortAt(i) {
    var pool = state.shortsPool;
    if (!pool.length) return;
    state.shortsIndex = ((i % pool.length) + pool.length) % pool.length;
    var v = pool[state.shortsIndex];
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));

    state.shortsClipStart = (v.duration > SHORTS_CLIP) ? Math.random() * (v.duration - SHORTS_CLIP) : 0;
    state.shortsReady = false;
    state.isScrubbing = false;
    el('shorts-bar').classList.remove('scrubbing');
    setShortsProgress(0);
    el('shorts-count').textContent = (state.shortsIndex + 1) + ' / ' + pool.length + ' • ' + state.shortsSource;
    el('shorts-title').textContent = cleanTitle(v.filename);
    recordHistory(v.id);
    renderShortsRail();   // ハートの状態は動画ごとに変わる

    video.muted = state.shortsMuted;
    video.src = mediaURL(v.id);
    video.load();
    tryPlayShorts();
    preloadNextShort();
}

function tryPlayShorts() {
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
    var p = video.play();
    if (p && p.catch) {
        p.catch(function () {
            // 音ありの自動再生が拒否されたらミュートで再挑戦する（ブラウザの既定動作）
            if (!video.muted) {
                state.shortsMuted = true;
                localStorage.setItem('shortsMuted', 'true');
                video.muted = true;
                renderShortsRail();
                video.play().catch(function () {});
            }
        });
    }
    el('shorts-pause').classList.remove('show');
}

// 次の1本をこっそり読み込み、送ったときの待ちを短くする
/** @type {HTMLVideoElement | null} */
var preloadEl = null;
function preloadNextShort() {
    if (state.shortsPool.length < 2) return;
    var next = state.shortsPool[(state.shortsIndex + 1) % state.shortsPool.length];
    setTimeout(function () {
        if (state.tab !== 'shorts') return;
        if (!preloadEl) {
            preloadEl = document.createElement('video');
            preloadEl.muted = true;
            preloadEl.preload = 'auto';
            preloadEl.style.display = 'none';
            document.body.appendChild(preloadEl);
        }
        var url = mediaURL(next.id);
        if (preloadEl.getAttribute('src') !== url) { preloadEl.src = url; preloadEl.load(); }
    }, 1500);
}

/// いま再生しているクリップの長さ（秒）。まだ読めていなければ 0。
function shortsClipLength() {
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
    if (!video.duration || !isFinite(video.duration)) return 0;
    return Math.max(0.1, Math.min(SHORTS_CLIP, video.duration - state.shortsClipStart));
}

/**
 * @param {number} pct
 */
function setShortsProgress(pct) {
    var p = Math.max(0, Math.min(1, pct)) * 100;
    el('shorts-bar-fill').style.width = p + '%';
    el('shorts-bar-knob').style.left = p + '%';
}

/// precise=false はドラッグ中。見た目は毎回更新しつつ、実際のシークは間引いて
/// 追従を軽くする（連続シークは読み込みが詰まりやすい）。
var lastScrubSeek = 0;
/**
 * @param {number} pct
 * @param {boolean} [precise]
 */
function scrubShortsTo(pct, precise) {
    setShortsProgress(pct);
    var clipLen = shortsClipLength();
    if (!clipLen) return;
    var now = Date.now();
    if (!precise && now - lastScrubSeek < 120) return;
    lastScrubSeek = now;

    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
    // 末尾ちょうどに合わせると自動送りが即発火してしまうので少し手前で止める
    var target = state.shortsClipStart + clipLen * Math.min(pct, 0.995);
    if (!precise && typeof video.fastSeek === 'function') {
        try { video.fastSeek(target); return; } catch (err) {}
    }
    try { video.currentTime = target; } catch (err) {}
}

function nextShort() { playShortAt(state.shortsIndex + 1); }
function prevShort() { playShortAt(state.shortsIndex - 1); }

function toggleShortsPlay() {
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
    var zoom = el('shorts-zoom');
    if (zoom && !zoom.classList.contains('hidden')) { zoom.classList.add('hidden'); return; }
    if (video.paused) { tryPlayShorts(); }
    else { video.pause(); el('shorts-pause').classList.add('show'); }
}

function pauseShorts() {
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
    if (video && !video.paused) video.pause();
}
function resumeShorts() {
    if (!state.shortsPool.length || !el('shorts-video').getAttribute('src')) return;
    // タブを離れている間に幅が変わっていることがあるので、枠を測り直してから再生する
    applyShortsZoom();
    updateZoomHint();
    tryPlayShorts();
}

var PHONE_ASPECT = 9 / 16;

function applyShortsZoom() {
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
    var frame = el('shorts-frame');
    var val = state.shortsZoom / 100;
    var videoAspect = (video.videoWidth && video.videoHeight) ? (video.videoWidth / video.videoHeight) : 0;

    if (isDesktop()) {
        // Mac: 映像を切り取って拡大するのではなく「枠そのもの」を動画の形に近づける。
        // 高さは常に目一杯なので、横長の動画ほど枠が横に広がって大きく見える。
        video.style.transform = 'scale(1)';
        var stage = el('shorts-stage');
        var railW = el('shorts-rail-d').offsetWidth || 48;
        var availH = Math.max(200, stage.clientHeight - 32);
        var availW = Math.max(200, stage.clientWidth - railW - 26);
        var target = videoAspect
            ? PHONE_ASPECT + (videoAspect - PHONE_ASPECT) * val
            : PHONE_ASPECT;
        target = Math.max(0.3, target);
        var w = availH * target, h = availH;
        if (w > availW) { w = availW; h = w / target; }
        frame.style.width = Math.round(w) + 'px';
        frame.style.height = Math.round(h) + 'px';
        return;
    }

    // スマホ: 枠は画面いっぱいのまま、映像を拡大して余白を埋める（従来どおり）
    frame.style.width = '';
    frame.style.height = '';
    if (!val) { video.style.transform = 'scale(1)'; return; }
    var viewAspect = frame.clientWidth / Math.max(1, frame.clientHeight);
    var srcAspect = videoAspect || viewAspect;
    var fill = srcAspect > viewAspect
        ? frame.clientHeight / (frame.clientWidth / srcAspect)
        : frame.clientWidth / (frame.clientHeight * srcAspect);
    fill = Math.max(1, fill);
    video.style.transform = 'scale(' + (1 + (fill - 1) * val) + ')';
}

function updateZoomHint() {
    var hint = el('shorts-zoom-hint');
    if (!hint) return;
    hint.textContent = isDesktop()
        ? (state.shortsZoom === 0 ? '縦型の枠（9:16）' : '枠を広げて大きく表示 ' + state.shortsZoom + '%')
        : (state.shortsZoom === 0 ? '全体を表示' : '拡大して余白を埋める ' + state.shortsZoom + '%');
}

/**
 * @param {string} id
 * @param {string} title
 * @param {string} svg
 * @param {boolean} on
 */
function railButton(id, title, svg, on) {
    return '<button class="rail-btn' + (on ? ' on' : '') + '" data-rail="' + esc(id) + '" title="' + esc(title) + '">' + svg + '</button>';
}
var ICO_MUTE = '<svg class="ico" viewBox="0 0 24 24"><path d="M3.6 2.2 2.2 3.6 7.6 9H3v6h4l5 5v-6.8l4.2 4.2c-.6.5-1.4.9-2.2 1.1v2.1c1.4-.3 2.7-.9 3.7-1.8l2.1 2.1 1.4-1.4zM12 4 9.9 6.1 12 8.2zm7 8c0 .8-.2 1.6-.5 2.3l1.5 1.5c.6-1.1 1-2.4 1-3.8 0-4-2.8-7.4-6.5-8.2v2.1C17.1 6.7 19 9.1 19 12"/></svg>';
var ICO_SOUND = '<svg class="ico" viewBox="0 0 24 24"><path d="M3 9v6h4l5 5V4L7 9zm13.5 3A4.5 4.5 0 0 0 14 7.97v8.05A4.47 4.47 0 0 0 16.5 12M14 3.23v2.06c2.9.86 5 3.54 5 6.71s-2.1 5.85-5 6.71v2.06c4-.91 7-4.49 7-8.77s-3-7.86-7-8.77"/></svg>';
var ICO_UP = '<svg class="ico" viewBox="0 0 24 24"><path d="m12 8-6 6 1.4 1.4L12 10.8l4.6 4.6L18 14z"/></svg>';
var ICO_DOWN = '<svg class="ico" viewBox="0 0 24 24"><path d="M7.4 8.6 6 10l6 6 6-6-1.4-1.4L12 13.2z"/></svg>';
var ICO_ZOOM = '<svg class="ico" viewBox="0 0 24 24"><path d="M4 4h6v2H6v4H4zm10 0h6v6h-2V6h-4zm4 10h2v6h-6v-2h4zM4 14h2v4h4v2H4z"/></svg>';
var ICO_FULL = '<svg class="ico" viewBox="0 0 24 24"><path d="M10 8.6 15.5 12 10 15.4zM21 6.5c-.2-1.7-.9-2.9-2.7-3.1C16.4 3.1 13.9 3 12 3s-4.4.1-6.3.4C3.9 3.6 3.2 4.8 3 6.5 2.9 7.7 2.8 9.3 2.8 12s.1 4.3.2 5.5c.2 1.7.9 2.9 2.7 3.1 1.9.3 4.4.4 6.3.4s4.4-.1 6.3-.4c1.8-.2 2.5-1.4 2.7-3.1.1-1.2.2-2.8.2-5.5s-.1-4.3-.2-5.5"/></svg>';
var ICO_SHUFFLE = '<svg class="ico" viewBox="0 0 24 24"><path d="M10.6 8.6 7 5H3v2h3.2l3 3zM14 5v2h2.6l-9 9H3v2h5.4l9.6-9.6V13h2V5zm2.6 11H14v2h2.6l-1.3 1.3 1.4 1.4L21 17l-4.3-3.7-1.4 1.4z"/></svg>';

var ICO_HEART = '<svg class="ico" viewBox="0 0 24 24"><path d="M12 21S3.5 14.6 3.5 9.2A4.7 4.7 0 0 1 12 6.3a4.7 4.7 0 0 1 8.5 2.9C20.5 14.6 12 21 12 21"/></svg>';

function currentShort() { return state.shortsPool[state.shortsIndex] || null; }

function renderShortsRail() {
    var cur = currentShort();
    var favOn = cur ? shortsFavIndex(cur.id) >= 0 : false;
    var html =
        railButton('shortfav', favOn ? 'お気に入りから外す' : 'お気に入りに追加', ICO_HEART, favOn) +
        railButton('mute', state.shortsMuted ? 'ミュート解除' : 'ミュート', state.shortsMuted ? ICO_MUTE : ICO_SOUND, false) +
        railButton('zoom', 'サイズ調整', ICO_ZOOM, state.shortsZoom > 0) +
        railButton('full', 'この動画を通常再生', ICO_FULL, false) +
        railButton('shuffle', 'シャッフルし直す', ICO_SHUFFLE, false) +
        railButton('prev', '前へ', ICO_UP, false) +
        railButton('next', '次へ', ICO_DOWN, false);
    el('shorts-rail-m').innerHTML = html;
    el('shorts-rail-d').innerHTML = html;
}

/**
 * @param {string} action
 */
function onRailAction(action) {
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
    if (action === 'mute') {
        state.shortsMuted = !state.shortsMuted;
        localStorage.setItem('shortsMuted', String(state.shortsMuted));
        video.muted = state.shortsMuted;
        if (!state.shortsMuted && video.paused) tryPlayShorts();
        renderShortsRail();
    } else if (action === 'shortfav') {
        var cur = currentShort();
        if (!cur) return;
        // 「どのクリップが良かったか」を残したいので開始位置ごと覚える
        var on = toggleShortsFav(cur.id, state.shortsClipStart);
        renderShortsRail();
        toast(on ? 'ショートのお気に入りに追加しました' : 'お気に入りから外しました');
    } else if (action === 'zoom') {
        el('shorts-zoom').classList.toggle('hidden');
        updateZoomHint();
    } else if (action === 'full') {
        // ショートの並びをそのまま再生リストにしてウォッチ画面を重ねる。
        // ホームの再生リストには触らない（表示中のカードと再生対象がずれるため）。
        if (!state.shortsPool[state.shortsIndex]) return;
        openMedia('shorts', state.shortsIndex, true);
    } else if (action === 'shuffle') {
        loadAllVideos(true).then(function (vids) {
            if (!vids.length) return;
            state.shortsPool = shuffle(vids);
            state.shortsSource = 'ALL VIDEOS';
            playShortAt(0);
            toast('シャッフルしました');
        }).catch(function () {});
    } else if (action === 'prev') prevShort();
    else if (action === 'next') nextShort();
}

// ======================= イベント配線 =======================
function bindShortsMedia() {
    var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));

    video.addEventListener('loadedmetadata', function () {
        if (state.shortsClipStart > 0) {
            try { video.currentTime = state.shortsClipStart; } catch (e) {}
        }
        state.shortsReady = true;
        applyShortsZoom();
    });

    video.addEventListener('timeupdate', function () {
        // ドラッグ中は再生位置にバーを引き戻さない。自動送りもここで止める
        // （終端付近を掴んだだけで次の動画へ飛んでしまうため）。
        if (state.isScrubbing) return;
        var clipLen = shortsClipLength();
        if (!clipLen) return;
        var elapsed = video.currentTime - state.shortsClipStart;
        if (elapsed >= clipLen) { nextShort(); return; }
        setShortsProgress(elapsed / clipLen);
    });

    video.addEventListener('ended', function () { nextShort(); });
    video.addEventListener('error', function () {
        if (state.shortsPool.length > 1) setTimeout(nextShort, 600);
    });
    video.addEventListener('play', function () { el('shorts-pause').classList.remove('show'); });

    el('shorts-tap').addEventListener('click', toggleShortsPlay);

    // シークバーは「押した位置へジャンプ」＋「掴んだままドラッグ」の両方に対応する。
    // マウスもタッチも同じ扱いにしたいのでポインタイベントを使う。
    var bar = el('shorts-bar');

    /**
     * @param {number} clientX
     */
    function pctAt(clientX) {
        var rect = bar.getBoundingClientRect();
        if (rect.width <= 0) return 0;
        return Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
    }

    bar.addEventListener('pointerdown', function (e) {
        if (!shortsClipLength()) return;
        e.preventDefault();
        e.stopPropagation();
        state.isScrubbing = true;
        bar.classList.add('scrubbing');
        // 掴んだ指／カーソルがバーの外へ出ても追従させる
        try { bar.setPointerCapture(e.pointerId); } catch (err) {}
        scrubShortsTo(pctAt(e.clientX), false);
    });

    bar.addEventListener('pointermove', function (e) {
        if (!state.isScrubbing) return;
        e.preventDefault();
        scrubShortsTo(pctAt(e.clientX), false);
    });

    /**
     * @param {PointerEvent} e
     */
    function endScrub(e) {
        if (!state.isScrubbing) return;
        e.stopPropagation();
        state.isScrubbing = false;
        bar.classList.remove('scrubbing');
        try { bar.releasePointerCapture(e.pointerId); } catch (err) {}
        scrubShortsTo(pctAt(e.clientX), true);   // 離した位置へ正確に合わせる
    }
    bar.addEventListener('pointerup', endScrub);
    bar.addEventListener('pointercancel', function () {
        state.isScrubbing = false;
        bar.classList.remove('scrubbing');
    });

    // ホイールは連続で飛ばないよう間引く
    var wheelLock = 0;
    el('panel-shorts').addEventListener('wheel', function (e) {
        e.preventDefault();
        var now = Date.now();
        if (now - wheelLock < 500) return;
        if (Math.abs(e.deltaY) < 30) return;
        wheelLock = now;
        if (e.deltaY > 0) nextShort(); else prevShort();
    }, { passive: false });

    var touchY = 0, touchX = 0;
    el('panel-shorts').addEventListener('touchstart', function (e) {
        touchY = e.changedTouches[0].screenY;
        touchX = e.changedTouches[0].screenX;
    }, { passive: true });
    el('panel-shorts').addEventListener('touchend', function (e) {
        if (state.isScrubbing) return;   // シークバー操作を送り／戻しと取り違えない
        var dy = e.changedTouches[0].screenY - touchY;
        var dx = e.changedTouches[0].screenX - touchX;
        if (Math.abs(dy) < 60 || Math.abs(dx) > Math.abs(dy)) return;
        if (dy < 0) nextShort(); else prevShort();
    }, { passive: true });

    var zoomBox = document.createElement('div');
    zoomBox.className = 'shorts-zoom hidden';
    zoomBox.id = 'shorts-zoom';
    zoomBox.innerHTML = '<label id="shorts-zoom-label">表示サイズ</label>' +
        '<input type="range" id="shorts-zoom-range" min="0" max="100" value="' + state.shortsZoom + '">' +
        '<div class="hint" id="shorts-zoom-hint"></div>';
    el('shorts-frame').appendChild(zoomBox);
    zoomBox.addEventListener('click', function (e) { e.stopPropagation(); });
    el('shorts-zoom-range').addEventListener('input', function () {
        state.shortsZoom = parseInt(/** @type {HTMLInputElement} */ (this).value, 10);
        localStorage.setItem('shortsZoom', String(state.shortsZoom));
        applyShortsZoom();
        updateZoomHint();
    });
    updateZoomHint();

    // 非表示のときに測ると 0 になるので、ショートタブを見ているときだけ測り直す
    window.addEventListener('resize', function () {
        if (state.tab !== 'shorts') return;
        applyShortsZoom();
        updateZoomHint();
    });
    document.addEventListener('visibilitychange', function () {
        if (document.hidden) pauseShorts();
    });
}

function bindGlobal() {
    // 同期のライフサイクル。定期ポーリングは LAN 常時接続の小さなサーバーには過剰なので、
    // 「タブを離れるとき送る／戻ってきたとき引く」だけにする。
    // これで「スマホで一時停止 → Mac に移動」という実際の使い方をほぼ全部カバーできる。
    // ショート用の visibilitychange は bindShortsMedia 側にあるので、そちらは触らず別に足す。
    document.addEventListener('visibilitychange', function () {
        if (document.hidden) { pushSync(true); return; }
        if (Date.now() - state.syncLastPullAt > SYNC_PULL_TTL) pullSync();
    });
    // unload では fetch が中断される。beacon だけが最後の1回を通せる。
    window.addEventListener('pagehide', function () { flushSyncBeacon(); });

    // ナビ
    var items = /** @type {NodeListOf<HTMLElement>} */ (document.querySelectorAll('.nav-item'));
    for (var i = 0; i < items.length; i++) {
        (function (btn) {
            btn.addEventListener('click', function () {
                var tab = btn.dataset.tab;
                // 同じタブの再タップは無視。ただしアルバム詳細を開いていれば一覧に戻す。
                if (tab === state.tab && !(tab === 'albums' && state.currentAlbum)) return;
                showTab(/** @type {string} */ (tab));
            });
        })(items[i]);
    }

    el('search-toggle').addEventListener('click', function () {
        var w = el('search-wrap');
        w.classList.toggle('open');
        if (w.classList.contains('open')) elInput('global-search').focus();
    });

    /** @type {ReturnType<typeof setTimeout> | null} */
    var searchTimer = null;
    elInput('global-search').addEventListener('input', function () {
        clearTimeout(searchTimer || undefined);
        searchTimer = setTimeout(function () {
            if (state.tab === 'home') applyHomeFilter();
            else if (state.tab === 'continue') renderContinue();
            else if (state.tab === 'albums') { if (state.currentAlbum) renderAlbumGrid(); else filterAlbums(); }
        }, 200);
    });

    el('refresh-btn').addEventListener('click', function () {
        var btn = this;
        btn.classList.add('spinning');
        state.allVideos = []; state.allVideosAt = 0; state.homeAll = [];
        state.trash = []; state.trashAt = 0;
        el('albums-list').dataset.loaded = '';
        loadAlbums(true).then(function () {
            if (state.tab === 'home') { el('home-feed').textContent = ''; ensureHome(); }
            if (state.tab === 'albums') { if (state.currentAlbum) openAlbum(state.currentAlbum.id, false); else ensureAlbums(); }
            if (state.tab === 'continue') ensureContinue();
            if (state.tab === 'shorts') { state.shortsPool = []; ensureShorts(); }
            toast('更新しました');
        }).catch(function () {}).then(function () {
            setTimeout(function () { btn.classList.remove('spinning'); }, 400);
        });
    });

    el('shutdown-btn').addEventListener('click', function () {
        if (!confirm('Ark Serverアプリを完全に終了します。よろしいですか？')) return;
        api('/server/shutdown', { method: 'POST' }).then(function () {
            toast('サーバーを終了します');
        }).catch(function (error) {
            if (!(error instanceof AuthError)) failToast(error, 'サーバーを終了できませんでした');
        });
    });

    el('detail-back').addEventListener('click', function () { history.back(); });
    elSelect('sort-select').addEventListener('change', renderAlbumGrid);
    el('rename-album-btn').addEventListener('click', renameCurrentAlbum);
    el('delete-album-btn').addEventListener('click', deleteCurrentAlbum);
    el('empty-trash-btn').addEventListener('click', emptyTrash);
    el('empty-trash-system-btn').addEventListener('click', emptyTrashToSystemTrash);
    el('album-shorts-btn').addEventListener('click', function () {
        if (!state.currentAlbum) return;
        var vids = state.albumFiltered.filter(function (v) { return !isPhoto(v); });
        if (!vids.length) { toast('再生できる動画がありません'); return; }
        startShortsWith(null, vids, state.currentAlbum.name);
    });

    // 一覧のクリックはまとめて拾う（大量のカードにハンドラを付けない）
    document.addEventListener('click', function (e) {
        var target = /** @type {Element} */ (e.target).closest ? /** @type {HTMLElement | null} */ (/** @type {Element} */ (e.target).closest('[data-action], [data-rail]')) : null;
        if (!target) return;
        var data = /** @type {Object<string, string>} */ (target.dataset);
        if (target.dataset.rail) { onRailAction(target.dataset.rail); return; }
        var action = target.dataset.action;
        // 選択モード中のカードは再生せずチェックの付け外しにする
        if (state.selectMode && action === 'play-album') {
            toggleSelected(data.id, target);
            return;
        }
        if (action === 'play-home') openMedia('home', parseInt(data.index, 10), true);
        else if (action === 'play-album') openMedia('album', parseInt(data.index, 10), true);
        else if (action === 'play-index') { openMedia(state.playerOrigin, parseInt(data.index, 10), false); }
        else if (action === 'play-queue') { openMedia('queue', parseInt(data.index, 10), true); }
        else if (action === 'seek') seekTo(parseFloat(data.time));
        else if (action === 'play-continue') openMedia('continue', parseInt(data.index, 10), true);
        else if (action === 'open-album') openAlbum(data.id, true);
        else if (action === 'play-short') startShortsWith(data.id, state.homeAll, 'おすすめショート');
    });

    // Mac のホバープレビュー
    if (canHover) {
        el('home-feed').addEventListener('mouseover', function (e) {
            var thumb = /** @type {Element} */ (e.target).closest ? /** @type {Element} */ (e.target).closest('.feed-thumb') : null;
            if (thumb && !thumb.querySelector('video')) attachPreview(/** @type {HTMLElement} */ (thumb));
        });
        el('home-feed').addEventListener('mouseout', function (e) {
            var thumb = /** @type {Element} */ (e.target).closest ? /** @type {Element} */ (e.target).closest('.feed-thumb') : null;
            if (thumb && (!e.relatedTarget || !thumb.contains(/** @type {Node} */ (e.relatedTarget)))) clearPreview();
        });
    }

    // プレイヤー
    el('stage-close').addEventListener('click', function () { closePlayer(state.isPlayerMini ? false : undefined); });
    el('stage-mini').addEventListener('click', minimizePlayer);
    el('stage-expand').addEventListener('click', expandPlayer);
    elButton('convert-btn').addEventListener('click', prepareCurrentMedia);
    el('arrow-prev').addEventListener('click', function () { navMedia(-1); });
    el('arrow-next').addEventListener('click', function () { navMedia(1); });
    if (supportsNativeHLS()) {
        var hlsOption = document.createElement('option');
        hlsOption.value = 'hls';
        hlsOption.textContent = '自動（HLS・その場で変換）';
        elSelect('quality-select').appendChild(hlsOption);
    }
    elSelect('quality-select').addEventListener('change', function () { changeQuality(this.value); });
    el('trash-btn').addEventListener('click', function () { removeCurrent('standard'); });
    el('restore-btn').addEventListener('click', restoreCurrentFromTrash);
    el('purge-btn').addEventListener('click', function () { removeCurrent('complete'); });
    el('system-trash-btn').addEventListener('click', function () { removeCurrent('systemTrash'); });
    el('queue-btn').addEventListener('click', addCurrentToQueue);
    el('playlist-btn').addEventListener('click', addCurrentToPlaylist);
    el('share-btn').addEventListener('click', copyCurrentLink);
    el('download-btn').addEventListener('click', downloadCurrentMedia);

    // --- お気に入り・詳細情報 ---
    el('fav-btn').addEventListener('click', function () {
        var media = playlistFor(state.playerOrigin)[state.playerIndex];
        if (!media) return;
        var on = toggleFavorite(media.id);
        updateFavButton();
        refreshCardOverlays();
        toast(on ? 'お気に入りに追加しました' : 'お気に入りから外しました');
    });
    el('info-btn').addEventListener('click', showInfo);
    el('info-close').addEventListener('click', function () { el('info-modal').classList.remove('open'); });
    el('info-modal').addEventListener('click', function (e) {
        if (e.target === this) this.classList.remove('open');
    });

    // --- 再生の設定 ---
    el('autoplay-btn').addEventListener('click', function () {
        state.playback.autoplay = !state.playback.autoplay;
        savePlayback(); updatePlaybackButtons();
        toast(state.playback.autoplay ? '自動再生: オン' : '自動再生: オフ');
    });
    el('repeat-btn').addEventListener('click', function () {
        var order = ['off', 'one', 'all'];
        state.playback.repeat = order[(order.indexOf(state.playback.repeat) + 1) % order.length];
        savePlayback(); updatePlaybackButtons();
    });
    el('shuffle-btn').addEventListener('click', function () {
        state.playback.shuffle = !state.playback.shuffle;
        savePlayback(); updatePlaybackButtons();
        toast(state.playback.shuffle ? 'シャッフル: オン' : 'シャッフル: オフ');
    });
    elSelect('rate-select').addEventListener('change', function () {
        state.playback.rate = parseFloat(this.value) || 1;
        savePlayback();
        var v = /** @type {HTMLVideoElement} */ (document.querySelector('#main-media'));
        if (v && v.tagName === 'VIDEO') v.playbackRate = state.playback.rate;
    });
    el('pip-btn').addEventListener('click', function () {
        var v = /** @type {HTMLVideoElement} */ (document.querySelector('#main-media'));
        if (!v || v.tagName !== 'VIDEO') return;
        if (document.pictureInPictureElement) { document.exitPictureInPicture().catch(function () {}); return; }
        if (!v.requestPictureInPicture) { toast('この環境では使えません'); return; }
        v.requestPictureInPicture().catch(function () { toast('ピクチャインピクチャを開始できません'); });
    });

    // --- 複数選択 ---
    el('select-btn').addEventListener('click', function () {
        if (state.selectMode) { exitSelectMode(); renderAlbumGrid(); }
        else enterSelectMode();
    });
    el('bulk-cancel').addEventListener('click', function () { exitSelectMode(); renderAlbumGrid(); });
    el('bulk-all').addEventListener('click', function () {
        var all = state.selected.length === state.albumFiltered.length;
        state.selected = all ? [] : state.albumFiltered.map(function (v) { return v.id; });
        updateBulkBar();
        renderAlbumGrid();
    });
    el('bulk-fav').addEventListener('click', bulkFavorite);
    el('bulk-move').addEventListener('click', bulkMove);
    el('bulk-restore').addEventListener('click', restoreSelectedFromTrash);

    // --- アップロード ---
    el('upload-btn').addEventListener('click', function () { el('file-input').click(); });
    el('file-input').addEventListener('change', function () {
        startUpload(/** @type {FileList} */ (/** @type {HTMLInputElement} */ (this).files));
        /** @type {HTMLInputElement} */ (this).value = '';   // 同じファイルを続けて選べるように空にしておく
    });
    el('upload-cancel').addEventListener('click', function () {
        uploadAborted = true;
        if (uploadXHR) uploadXHR.abort();
        el('upload-bar').classList.add('hidden');
        toast('アップロードを中止しました');
    });

    var dz = el('album-detail');
    var dragDepth = 0;
    dz.addEventListener('dragenter', function (e) {
        if (!state.currentAlbum || isVirtualAlbumID(state.currentAlbum.id)) return;
        e.preventDefault(); dragDepth++; dz.classList.add('dragging');
    });
    dz.addEventListener('dragover', function (e) {
        if (!state.currentAlbum || isVirtualAlbumID(state.currentAlbum.id)) return;
        e.preventDefault(); /** @type {DataTransfer} */ (e.dataTransfer).dropEffect = 'copy';
    });
    dz.addEventListener('dragleave', function () {
        dragDepth = Math.max(0, dragDepth - 1);
        if (!dragDepth) dz.classList.remove('dragging');
    });
    dz.addEventListener('drop', function (e) {
        if (!state.currentAlbum || isVirtualAlbumID(state.currentAlbum.id)) return;
        e.preventDefault();
        dragDepth = 0; dz.classList.remove('dragging');
        if (e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files.length) startUpload(e.dataTransfer.files);
    });

    // --- アルバムの選択シート / 作成 ---
    el('picker-list').addEventListener('click', function (e) {
        var btn = /** @type {Element} */ (e.target).closest ? /** @type {HTMLElement | null} */ (/** @type {Element} */ (e.target).closest('[data-pick]')) : null;
        if (!btn || !pickerChoice) return;
        for (var i = 0; i < state.albums.length; i++) {
            if (state.albums[i].id === btn.dataset.pick) { pickerChoice(state.albums[i]); return; }
        }
    });
    el('picker-close').addEventListener('click', closeAlbumPicker);
    el('picker-modal').addEventListener('click', function (e) { if (e.target === this) closeAlbumPicker(); });
    elButton('create-ok').addEventListener('click', submitCreateAlbum);
    el('create-cancel').addEventListener('click', function () { el('create-modal').classList.remove('open'); });
    el('create-modal').addEventListener('click', function (e) { if (e.target === this) this.classList.remove('open'); });
    elInput('create-name').addEventListener('keydown', function (e) { if (e.key === 'Enter') submitCreateAlbum(); });
    el('bulk-trash').addEventListener('click', function () { bulkRemove('standard'); });
    el('bulk-purge').addEventListener('click', function () { bulkRemove('complete'); });
    el('bulk-system-trash').addEventListener('click', function () { bulkRemove('systemTrash'); });
    albumObserver.observe(el('album-sentinel'));
    el('manga-toggle').addEventListener('click', function () {
        state.mangaMode = !state.mangaMode;
        localStorage.setItem('isMangaMode', String(state.mangaMode));
        updateMangaButton();
    });
    el('watch-shorts').addEventListener('click', function () {
        var v = playlistFor(state.playerOrigin)[state.playerIndex];
        if (!v) return;
        closePlayer(false);
        startShortsWith(v.id, playlistFor(state.playerOrigin), state.currentAlbum && state.playerOrigin === 'album' ? state.currentAlbum.name : 'おすすめ');
    });

    initRemote();
    initCompanion();

    // ログイン
    el('login-btn').addEventListener('click', submitPIN);
    elInput('pin-input').addEventListener('keydown', function (e) { if (e.key === 'Enter') submitPIN(); });

    feedObserver.observe(el('home-sentinel'));
}

function bindKeyboard() {
    // カードは div なので、Enter / Space で押せるようにする（Tab で辿れる）
    document.addEventListener('keydown', function (e) {
        if (e.key !== 'Enter' && e.key !== ' ') return;
        var node = /** @type {HTMLElement | null} */ (document.activeElement);
        if (!node || !node.dataset || !node.dataset.action) return;
        e.preventDefault();
        node.click();
    });

    document.addEventListener('keydown', function (e) {
        var tag = document.activeElement ? document.activeElement.tagName : '';
        if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') {
            if (e.key === 'Escape') /** @type {HTMLElement} */ (document.activeElement).blur();
            return;
        }

        var playerOpen = el('player-modal').classList.contains('open');
        if (playerOpen) {
            var media = /** @type {HTMLVideoElement} */ (document.querySelector('#main-media'));
            var isVideo = media && media.tagName === 'VIDEO';
            if (e.key === 'Escape') { e.preventDefault(); closePlayer(state.isPlayerMini ? false : undefined); return; }
            if (!isVideo) {
                if (e.key === 'ArrowLeft') { e.preventDefault(); navMedia(-1); }
                if (e.key === 'ArrowRight') { e.preventDefault(); navMedia(1); }
                if (e.key === 'f' || e.key === 'F') { e.preventDefault(); toggleFullscreen(document.documentElement); }
                return;
            }
            switch (e.key.toLowerCase()) {
                case ' ': case 'k':
                    e.preventDefault(); if (media.paused) media.play(); else media.pause(); break;
                case 'j': e.preventDefault(); media.currentTime = Math.max(0, media.currentTime - 5); break;
                case 'l': e.preventDefault(); media.currentTime = Math.min(media.duration || 0, media.currentTime + 5); break;
                case 'arrowleft':
                    e.preventDefault();
                    if (e.shiftKey) navMedia(-1); else media.currentTime = Math.max(0, media.currentTime - 5);
                    break;
                case 'arrowright':
                    e.preventDefault();
                    if (e.shiftKey) navMedia(1); else media.currentTime = Math.min(media.duration || 0, media.currentTime + 5);
                    break;
                case 'arrowup': e.preventDefault(); media.volume = Math.min(1, media.volume + 0.1); break;
                case 'arrowdown': e.preventDefault(); media.volume = Math.max(0, media.volume - 0.1); break;
                case 'm': e.preventDefault(); media.muted = !media.muted; break;
                case 'f': e.preventDefault(); toggleFullscreen(media); break;
                case 'n': e.preventDefault(); navMedia(1); break;
                case 'p': e.preventDefault(); navMedia(-1); break;
                case 'i': e.preventDefault(); if (state.isPlayerMini) expandPlayer(); else minimizePlayer(); break;
                case 'q': e.preventDefault(); addCurrentToQueue(); break;
            }
            return;
        }

        if (state.tab === 'shorts') {
            if (e.key === 'ArrowUp') { e.preventDefault(); prevShort(); return; }
            if (e.key === 'ArrowDown') { e.preventDefault(); nextShort(); return; }
            if (e.key === ' ') { e.preventDefault(); toggleShortsPlay(); return; }
            if (e.key === 'm' || e.key === 'M') { e.preventDefault(); onRailAction('mute'); return; }
            if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
                e.preventDefault();
                var clipLen = shortsClipLength();
                if (!clipLen) return;
                var video = /** @type {HTMLVideoElement} */ (el('shorts-video'));
                var elapsed = video.currentTime - state.shortsClipStart;
                var step = e.key === 'ArrowRight' ? 5 : -5;
                scrubShortsTo((elapsed + step) / clipLen, true);
                return;
            }
        }

        // タブ切り替えショートカット（1/2/3）
        if (e.key === '1') showTab('home');
        if (e.key === '2') showTab('shorts');
        if (e.key === '3') showTab('continue');
        if (e.key === '4') showTab('albums');
        if (e.key === '/') { e.preventDefault(); el('search-wrap').classList.add('open'); elInput('global-search').focus(); }
    });
}

/**
 * @param {HTMLElement} node
 */
function toggleFullscreen(node) {
    if (!document.fullscreenElement) {
        var req = node.requestFullscreen || /** @type {HTMLElement & { webkitRequestFullscreen?: () => Promise<void> }} */ (node).webkitRequestFullscreen;
        if (req) req.call(node).catch(function () {});
    } else {
        var exit = document.exitFullscreen || document.webkitExitFullscreen;
        if (exit) exit.call(document).catch(function () {});
    }
}

// ======================= 起動 =======================
/**
 * @param {boolean} [afterLogin]
 */
function boot(afterLogin) {
    loadAlbums(true).then(function () {
        el('login-modal').classList.remove('open');
        // 同期の往復で起動を遅らせない。投げっぱなしにして、解決したら
        // mergeSyncDoc → refreshCardOverlays で後から追いつく。
        // その直後に「ローカルにしかない分」を押し戻す経路が、そのまま初回移行の吸い上げになる。
        pullSync().then(function () { if (state.syncDirty) pushSync(true); }).catch(function () {});
        renderShortsRail();
        applyLocation(!afterLogin);
    }).catch(function (e) {
        if (e instanceof AuthError) return;
        showLoadFailure(el('home-state'), e);
    });
}

// 「ローカルを読む → 移行 → GET でマージ → PUT」の順序が、初回同期でサーバーの空データに
// 上書きされないための本体。順序が安全性そのものなので入れ替えないこと。
state.progress = loadProgress();
state.queue = readJSON(QUEUE_KEY, []);
state.history = readJSON(HISTORY_KEY, []);
state.historyRemoved = readJSON(HISTORY_REMOVED_KEY, {});
migrateLocalSync();                     // 旧形式(配列)の favorites / shortsFavs をマップへ
state.favMarks = readJSON(FAV_KEY, {});
state.shortsFavMarks = readJSON(SHORTFAV_KEY, {});
rebuildFavorites();
rebuildShortsFavs();
state.syncDirty = true;                 // サーバーが空でも自分の分が必ず1回押し戻されるように
var savedPlayback = readJSON(PLAYBACK_KEY, null);
if (savedPlayback) {
    for (var pk in state.playback) {
        if (Object.prototype.hasOwnProperty.call(savedPlayback, pk)) /** @type {Object<string, unknown>} */ (/** @type {unknown} */ (state.playback))[pk] = savedPlayback[pk];
    }
}
updatePlaybackButtons();
bindGlobal();
bindConnection();
bindShortsMedia();
bindKeyboard();
renderShortsRail();
history.replaceState({ view: 'tab', tab: 'home' }, '', location.hash || '#home');
boot(false);
