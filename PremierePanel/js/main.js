/* Anında Relink — Premiere Pro panel.
 * Asks the Anında app (localhost:47321) where offline media files are now,
 * then relinks them in the project via ExtendScript. */
(function () {
  'use strict';

  var PORT = 47321;
  var T = {
    tr: {
      scan: 'Çevrimdışı Medyayı Tara', relinkAll: 'Bulunanları Bağla', all: 'Tümü', found: 'Bulundu',
      multiple: 'Birden fazla', offline: 'Kapalı diskte', missing: 'Bulunamadı', done: 'Bağlandı',
      connOk: 'Anında bağlı · {n} nesne', connBad: 'Anında veritabanı bulunamadı — Anında’yı bir kez açıp tarama yapın',
      connDb: 'Anında kapalı · kayıtlı veritabanından okunuyor ({n} nesne)',
      noProject: 'Açık proje yok.', noneOffline: 'Projede çevrimdışı medya yok. 🎉',
      empty: 'Projedeki çevrimdışı dosyaları bulmak için “Çevrimdışı Medyayı Tara”ya basın.<br>Anında tüm disklerinizi bellekte tuttuğu için sonuç milisaniyeler içinde gelir.',
      summary: '<b>{n}</b> çevrimdışı · <b>{f}</b> bulundu · <b>{m}</b> birden fazla · <b>{o}</b> kapalı diskte · <b>{x}</b> bulunamadı — Anında <b>{ms} ms</b>’de çözdü',
      offmsg: '“{d}” diskinde — disk bağlı değil. Bağlayıp tekrar tarayın.',
      missingMsg: 'Hiçbir diskte bu adla dosya yok.', search: 'Ara', relinkOne: 'Bağla', copy: 'Yolu kopyala',
      failMsg: 'Bağlanamadı', relinking: 'Bağlanıyor… {i}/{n}', relinked: '<b>{ok}</b> dosya bağlandı, <b>{bad}</b> başarısız ({s} sn)',
      rescanLbl: 'Bağladıktan sonra yeniden tara', scanning: 'Taranıyor…', foot: 'Çift seçenek varsa listeden doğru dosyayı seçin.',
      notRunning: 'Anında veritabanı bulunamadı. Anında’yı bir kez açıp disklerin taranmasını bekleyin.', offlineCand: 'kapalı', old: 'Eski: ',
      noResults: 'Sonuç yok', bin: 'Klasör: ', otherExt: 'Farklı uzantıya bağlamaya izin ver (ör. .mov → .mp4)',
    },
    en: {
      scan: 'Scan Offline Media', relinkAll: 'Relink Found', all: 'All', found: 'Found',
      multiple: 'Multiple', offline: 'On offline disk', missing: 'Missing', done: 'Relinked',
      connOk: 'Anında connected · {n} objects', connBad: 'No Anında database found — open Anında once and let it scan',
      connDb: 'Anında closed · reading its saved database ({n} objects)',
      noProject: 'No open project.', noneOffline: 'No offline media in this project. 🎉',
      empty: 'Press “Scan Offline Media” to locate offline files in this project.<br>Anında keeps all your disks in memory, so answers come back in milliseconds.',
      summary: '<b>{n}</b> offline · <b>{f}</b> found · <b>{m}</b> multiple · <b>{o}</b> on offline disks · <b>{x}</b> missing — resolved by Anında in <b>{ms} ms</b>',
      offmsg: 'On “{d}” — that disk is not connected. Connect it and scan again.',
      missingMsg: 'No file with this name on any disk.', search: 'Search', relinkOne: 'Relink', copy: 'Copy path',
      failMsg: 'Could not relink', relinking: 'Relinking… {i}/{n}', relinked: '<b>{ok}</b> files relinked, <b>{bad}</b> failed ({s} s)',
      rescanLbl: 'Rescan after relinking', scanning: 'Scanning…', foot: 'When there are several matches, pick the right file from the list.',
      notRunning: 'No Anında database found. Open Anında once and let it scan your disks.', offlineCand: 'offline', old: 'Old: ',
      noResults: 'No results', bin: 'Bin: ', otherExt: 'Allow relinking to a different extension (e.g. .mov → .mp4)',
    },
  };
  var lang = 'tr';
  function t(k, vars) {
    var s = (T[lang] && T[lang][k]) || T.en[k] || k;
    if (vars) for (var v in vars) s = s.split('{' + v + '}').join(String(vars[v]));
    return s;
  }
  function esc(s) {
    return String(s == null ? '' : s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
  }
  function $(id) { return document.getElementById(id); }

  // ---------- file-type helpers ----------
  // Premiere / Adobe cache & sidecar files that must never be used for relinking.
  var JUNK_EXT = ['ims', 'pek', 'cfa', 'xmp', 'mcdb', 'pkf', 'prmdc', 'mpgindex', 'prv', 'idx', 'thm', 'lrv',
                  'xml', 'db', 'sqlite', 'ds_store', 'tmp', 'part', 'crdownload', 'aep', 'prproj', 'prel', 'plist'];
  var JUNK_DIR = /\/(media cache( files)?|peak files|adobe\/common|\.trash(es)?|\.fseventsd|\.spotlight-v100|caches)(\/|$)/i;
  // Windows projects carry paths like C:\\Users\\x\\clip.mp4 — treat both / and \\ as separators.
  function normPath(p) { return String(p || '').replace(/\\/g, '/'); }
  function baseName(p) { p = normPath(p); var i = p.lastIndexOf('/'); return i >= 0 ? p.slice(i + 1) : p; }
  function extOf(p) {
    var b = baseName(p);
    var i = b.lastIndexOf('.');
    return i > 0 ? b.slice(i + 1).toLowerCase() : '';
  }
  function isJunk(p) { return JUNK_EXT.indexOf(extOf(p)) >= 0 || JUNK_DIR.test(String(p || '')); }
  function wantedName(r) {
    // Prefer the real file name from the old media path (it always carries the extension).
    var b = baseName(r.orig);
    if (b && extOf(b)) return b;
    return r.name;
  }
  function wantedExt(r) { return extOf(r.orig) || extOf(r.name); }
  function allowOtherExt() { var c = $('otherExt'); return !!(c && c.checked); }
  function acceptable(r, path) {
    if (!path || isJunk(path)) return false;
    var w = wantedExt(r);
    if (!w || allowOtherExt()) return true;
    return extOf(path) === w;
  }
  // Re-evaluates a row's candidates with the extension / junk rules.
  function sanitize(r) {
    if (r.status === 'done') return r;
    var c = (r.candidates || []).filter(function (x) { return acceptable(r, x.path); });
    r.candidates = c;
    var on = c.filter(function (x) { return x.online; });
    if (on.length) {
      var keep = on.filter(function (x) { return x.path === r.choice; })[0];
      r.choice = keep ? keep.path : on[0].path;
      if (r.status !== 'found' || !keep) r.status = on.length === 1 ? 'found' : 'multiple';
      if (r.status === 'found' && on.length > 1 && !keep) r.status = 'multiple';
    } else if (c.length) {
      r.status = 'offline'; r.choice = ''; r.disk = c[0].disk; r.path = c[0].path;
    } else {
      r.status = r.status === 'fail' ? 'fail' : 'missing'; r.choice = '';
    }
    return r;
  }

  // ---------- transport ----------
  var nodeReq = (typeof require === 'function') ? require : (window.cep_node && window.cep_node.require);
  var http = null;
  try { http = nodeReq ? nodeReq('http') : null; } catch (e) { http = null; }

  function api(method, path, body) {
    return new Promise(function (resolve, reject) {
      var data = body ? JSON.stringify(body) : null;
      if (http) {
        var headers = {};
        if (data) { headers['Content-Type'] = 'application/json'; headers['Content-Length'] = Buffer.byteLength(data); }
        var req = http.request({ host: '127.0.0.1', port: PORT, method: method, path: path, headers: headers }, function (res) {
          var chunks = [];
          res.on('data', function (c) { chunks.push(c); });
          res.on('end', function () {
            try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); } catch (e) { reject(e); }
          });
        });
        req.on('error', reject);
        req.setTimeout(60000, function () { req.destroy(new Error('timeout')); });
        if (data) req.write(data);
        req.end();
      } else {
        fetch('http://127.0.0.1:' + PORT + path, { method: method, body: data, headers: { 'Content-Type': 'application/json' } })
          .then(function (r) { return r.json(); }).then(resolve, reject);
      }
    });
  }

  // Ask the running app; if it is closed, read its saved database directly.
  function resolveItems(payload) {
    return api('POST', '/relink', { items: payload }).catch(function () {
      if (!window.AnindaDB || !AnindaDB.available()) throw new Error('nodb');
      var t0 = Date.now();
      var results = AnindaDB.resolve(payload);
      return { results: results, ms: Date.now() - t0, local: true };
    });
  }

  function searchFiles(q, ext) {
    return api('GET', '/search?limit=300&q=' + encodeURIComponent(q) + (ext ? '&ext=' + encodeURIComponent(ext) : '')).catch(function () {
      if (!window.AnindaDB || !AnindaDB.available()) throw new Error('nodb');
      return { results: AnindaDB.search(q, ext, 300) };
    });
  }

  function jsx(code) {
    return new Promise(function (resolve) {
      if (!window.__adobe_cep__) { resolve(null); return; }
      window.__adobe_cep__.evalScript(code, function (r) { resolve(r); });
    });
  }

  // ---------- state ----------
  var rows = [];
  var filter = 'all';
  var lastMs = 0;
  var busy = false;
  var connected = false;

  function counts() {
    var c = { all: rows.length, found: 0, multiple: 0, offline: 0, missing: 0, done: 0 };
    rows.forEach(function (r) { if (c[r.status] !== undefined) c[r.status]++; if (r.status === 'fail') c.missing++; });
    return c;
  }

  function linkable() {
    return rows.filter(function (r) { return (r.status === 'found' || r.status === 'multiple') && r.choice && acceptable(r, r.choice); });
  }

  // ---------- UI ----------
  function applyLanguage() {
    $('scanBtn').textContent = t('scan');
    $('rescanLbl').textContent = t('rescanLbl');
    $('otherExtLbl').textContent = t('otherExt');
    $('foot').textContent = t('foot');
    renderTabs();
    updateButtons();
    render();
  }

  function renderTabs() {
    var c = counts();
    var btns = $('tabs').querySelectorAll('button');
    for (var i = 0; i < btns.length; i++) {
      var f = btns[i].getAttribute('data-f');
      btns[i].textContent = t(f) + (rows.length ? ' (' + (c[f] || 0) + ')' : '');
      btns[i].className = f === filter ? 'on' : '';
    }
  }

  function updateButtons() {
    var n = linkable().length;
    $('relinkBtn').textContent = t('relinkAll') + (n ? ' (' + n + ')' : '');
    $('relinkBtn').disabled = busy || n === 0;
    $('scanBtn').disabled = busy;
  }

  function setSummary(html) { $('summary').innerHTML = html || ''; }

  function summaryText() {
    var c = counts();
    return t('summary', { n: rows.length, f: c.found + c.done, m: c.multiple, o: c.offline, x: c.missing, ms: lastMs });
  }

  var ICON = { found: '✓', multiple: '◆', offline: '⏏', missing: '✕', done: '✓', fail: '!' };

  function rowHtml(r, idx) {
    var h = '<div class="row" data-i="' + idx + '">';
    h += '<div class="st ' + r.status + '">' + (ICON[r.status] || '') + '</div><div>';
    h += '<div class="name">' + esc(r.name) + '</div>';
    if (r.orig) h += '<div class="sub">' + t('old') + esc(r.orig) + '</div>';
    if (r.status === 'found' || r.status === 'done') {
      h += '<div class="sub new">→ ' + esc(r.choice || r.path) + '</div>';
    } else if (r.status === 'multiple') {
      h += '<select data-act="choose">';
      r.candidates.forEach(function (c) {
        var label = c.path + '  —  ' + c.disk + (c.online ? '' : ' (' + t('offlineCand') + ')');
        h += '<option value="' + esc(c.path) + '"' + (c.online ? '' : ' disabled') + (c.path === r.choice ? ' selected' : '') + '>' + esc(label) + '</option>';
      });
      h += '</select>';
    } else if (r.status === 'offline') {
      h += '<div class="sub offmsg">' + esc(t('offmsg', { d: r.disk })) + '</div>';
      h += '<div class="sub">' + esc(r.path) + '</div>';
    } else if (r.status === 'missing' || r.status === 'fail') {
      h += '<div class="sub">' + esc(r.status === 'fail' ? t('failMsg') + (r.msg ? ' (' + r.msg + ')' : '') : t('missingMsg')) + '</div>';
      h += '<div class="searchbox"><input data-act="q" value="' + esc(wantedName(r)) + '"><button class="small" data-act="search">' + t('search') + '</button></div>';
    }
    h += '</div><div>';
    if (r.status === 'found' || r.status === 'multiple') h += '<button class="small" data-act="one">' + t('relinkOne') + '</button>';
    if (r.status === 'offline') h += '<button class="small" data-act="copy">' + t('copy') + '</button>';
    h += '</div></div>';
    return h;
  }

  function render() {
    renderTabs();
    updateButtons();
    var list = $('list');
    if (!rows.length) {
      list.innerHTML = '<div class="empty">' + (list.getAttribute('data-msg') || t('empty')) + '</div>';
      return;
    }
    var html = '';
    var shown = 0;
    rows.forEach(function (r, i) {
      if (filter !== 'all' && r.status !== filter && !(filter === 'missing' && r.status === 'fail')) return;
      if (shown++ > 3000) return;
      html += rowHtml(r, i);
    });
    list.innerHTML = html || '<div class="empty">' + t('noResults') + '</div>';
  }

  function copyText(s) {
    var ta = document.createElement('textarea');
    ta.value = s;
    document.body.appendChild(ta);
    ta.select();
    try { document.execCommand('copy'); } catch (e) {}
    document.body.removeChild(ta);
  }

  // ---------- actions ----------
  function scan() {
    if (busy) return Promise.resolve();
    busy = true;
    updateButtons();
    setSummary(t('scanning'));
    return jsx('aninda_listOffline()').then(function (raw) {
      var data;
      try { data = JSON.parse(raw); } catch (e) { data = { error: String(raw) }; }
      if (data.error) {
        rows = [];
        $('list').setAttribute('data-msg', data.error === 'noproject' ? t('noProject') : esc(data.error));
        setSummary('');
        return;
      }
      if (!data.items.length) {
        rows = [];
        $('list').setAttribute('data-msg', t('noneOffline'));
        setSummary('');
        return;
      }
      $('list').removeAttribute('data-msg');
      var payload = data.items.map(function (i) {
        var b = baseName(i.path);
        return { id: i.id, path: normPath(i.path), name: (b && extOf(b)) ? b : i.name, ext: extOf(i.path) || extOf(i.name) };
      });
      return resolveItems(payload).then(function (res) {
        lastMs = res.ms || 0;
        var byId = {};
        (res.results || []).forEach(function (r) { byId[r.id] = r; });
        rows = data.items.map(function (i) {
          var r = byId[i.id] || { status: 'missing', candidates: [] };
          return {
            id: i.id, name: i.name, bin: i.bin, orig: i.path, status: r.status, path: r.path || '',
            disk: r.disk || '', candidates: r.candidates || [], choice: (r.status === 'found' || r.status === 'multiple') ? r.path : '',
          };
        }).map(sanitize);
        setSummary(summaryText());
      }, function () {
        rows = [];
        $('list').setAttribute('data-msg', t('notRunning'));
        setSummary('');
      });
    }).then(function () { busy = false; render(); }, function () { busy = false; render(); });
  }

  function relink(list) {
    list = list.filter(function (r) { return r.choice && acceptable(r, r.choice); });
    if (!list.length) return Promise.resolve();
    busy = true;
    updateButtons();
    var start = Date.now();
    var okN = 0, badN = 0;
    var chunks = [];
    for (var i = 0; i < list.length; i += 100) chunks.push(list.slice(i, i + 100));
    var byId = {};
    list.forEach(function (r) { byId[r.id] = r; });
    var done = 0;
    var p = Promise.resolve();
    chunks.forEach(function (chunk) {
      p = p.then(function () {
        setSummary(t('relinking', { i: done, n: list.length }));
        var arg = JSON.stringify(chunk.map(function (r) { return { id: r.id, path: r.choice }; }));
        return jsx('aninda_relink(' + JSON.stringify(arg) + ')').then(function (raw) {
          var res;
          try { res = JSON.parse(raw); } catch (e) { res = { results: [] }; }
          (res.results || []).forEach(function (x) {
            var r = byId[x.id];
            if (!r) return;
            if (x.ok) { r.status = 'done'; okN++; } else { r.status = 'fail'; r.msg = x.msg; badN++; }
          });
          done += chunk.length;
        });
      });
    });
    return p.then(function () {
      busy = false;
      var secs = ((Date.now() - start) / 1000).toFixed(1);
      var msg = t('relinked', { ok: okN, bad: badN, s: secs });
      render();
      if ($('rescanAfter').checked && okN > 0) {
        return scan().then(function () { setSummary(msg + ' · ' + summaryText()); });
      }
      setSummary(msg);
    });
  }

  // ---------- events ----------
  $('scanBtn').addEventListener('click', function () { scan(); });
  $('otherExt').addEventListener('change', function () { if (rows.length) scan(); });
  $('relinkBtn').addEventListener('click', function () { relink(linkable()); });
  $('tabs').addEventListener('click', function (e) {
    var f = e.target.getAttribute && e.target.getAttribute('data-f');
    if (!f) return;
    filter = f;
    render();
  });
  $('list').addEventListener('change', function (e) {
    if (e.target.getAttribute('data-act') !== 'choose') return;
    var i = +e.target.closest('.row').getAttribute('data-i');
    rows[i].choice = e.target.value;
  });
  $('list').addEventListener('keydown', function (e) {
    if (e.key === 'Enter' && e.target.getAttribute('data-act') === 'q') {
      var b = e.target.parentNode.querySelector('[data-act="search"]');
      if (b) b.click();
    }
  });
  $('list').addEventListener('click', function (e) {
    var act = e.target.getAttribute && e.target.getAttribute('data-act');
    if (!act) return;
    var rowEl = e.target.closest('.row');
    var i = +rowEl.getAttribute('data-i');
    var r = rows[i];
    if (act === 'one') {
      relink([r]);
    } else if (act === 'copy') {
      copyText(r.path);
    } else if (act === 'search') {
      var q = rowEl.querySelector('[data-act="q"]').value.trim();
      if (!q) return;
      var w = wantedExt(r);
      searchFiles(q, w && !allowOtherExt() ? w : '').then(function (res) {
        var c = (res.results || []).filter(function (x) { return acceptable(r, x.path); });
        if (!c.length) { e.target.textContent = t('noResults'); return; }
        // exact name matches first, then online, then shorter paths
        var want = baseName(q).toLowerCase();
        c.sort(function (a, b) {
          var ea = baseName(a.path).toLowerCase() === want ? 0 : 1, eb = baseName(b.path).toLowerCase() === want ? 0 : 1;
          if (ea !== eb) return ea - eb;
          if (a.online !== b.online) return a.online ? -1 : 1;
          return a.path.length - b.path.length;
        });
        r.candidates = c.slice(0, 40);
        var firstOnline = r.candidates.filter(function (x) { return x.online; })[0];
        r.status = firstOnline ? 'multiple' : 'offline';
        r.choice = firstOnline ? firstOnline.path : '';
        if (!firstOnline) { r.disk = c[0].disk; r.path = c[0].path; }
        render();
      }, function () { setSummary(t('notRunning')); });
    }
  });

  // ---------- connection ----------
  function ping() {
    api('GET', '/ping').then(function (res) {
      if (res.language && res.language !== lang && T[res.language]) { lang = res.language; applyLanguage(); }
      var n = 0;
      (res.volumes || []).forEach(function (v) { if (v.enabled) n += v.objects || 0; });
      connected = true;
      $('conn').className = 'conn ok';
      $('connText').textContent = t('connOk', { n: n.toLocaleString(lang === 'tr' ? 'tr-TR' : 'en-US') });
    }, function () {
      connected = false;
      var n = -1;
      try { if (window.AnindaDB && AnindaDB.available()) { AnindaDB.load(); n = AnindaDB.objectCount(); } } catch (e) { n = -1; }
      if (n > 0) {
        $('conn').className = 'conn db';
        $('connText').textContent = t('connDb', { n: n.toLocaleString(lang === 'tr' ? 'tr-TR' : 'en-US') });
      } else {
        $('conn').className = 'conn';
        $('connText').textContent = t('connBad');
      }
    });
  }

  applyLanguage();
  jsx('aninda_host()').then(function (h) {
    var label = h === 'AEFT' ? 'After Effects' : 'Premiere Pro';
    $('hostLbl').textContent = label;
  });
  ping();
  setInterval(ping, 5000);
})();
