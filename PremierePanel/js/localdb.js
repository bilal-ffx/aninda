/* Anında Relink — direct reader for Anında's saved index files.
 * Used when the Anında app is not running. Mirrors the app's on-disk format
 * (VolumeIndex.save) and its relink matching rules (RelinkService). */
(function (global) {
  'use strict';
  var nodeReq = (typeof require === 'function') ? require : (global.cep_node && global.cep_node.require);
  var fs = null, os = null;
  try { fs = nodeReq('fs'); os = nodeReq('os'); } catch (e) { fs = null; }

  var MAGIC = 0x31444E41;
  var F_DIR = 1, F_DELETED = 2, F_ROOT = 8;
  var cache = {};       // file -> parsed volume
  var lastMetaKey = '';
  var vols = [];

  function dbDir() { return os ? os.homedir() + '/Library/Application Support/Aninda' : ''; }

  function safeId(id) {
    var out = '';
    for (var i = 0; i < id.length; i++) {
      var c = id.charAt(i);
      out += (/[A-Za-z0-9\-]/.test(c) || (c.charCodeAt(0) > 127 && c.toLowerCase() !== c.toUpperCase())) ? c : '_';
    }
    return out;
  }

  function u64(buf, off) { return buf.readUInt32LE(off) + buf.readUInt32LE(off + 4) * 4294967296; }
  function i64(buf, off) { return buf.readUInt32LE(off) + buf.readInt32LE(off + 4) * 4294967296; }

  function parse(buf) {
    if (buf.length < 40 || buf.readUInt32LE(0) !== MAGIC || buf.readUInt32LE(4) !== 1) return null;
    if (buf.byteOffset % 8 !== 0) {
      var ab = new ArrayBuffer(buf.length);
      new Uint8Array(ab).set(buf);
      buf = Buffer.from(ab);
    }
    var n = u64(buf, 8), nn = u64(buf, 16), nl = u64(buf, 24), ns = u64(buf, 32);
    var o = 40;
    var v = { buf: buf, n: n };
    v.sizeAt = o; o += 8 * n;
    v.mtimeAt = o; o += 8 * n;
    v.nameOff = new Uint32Array(buf.buffer, buf.byteOffset + o, n); o += 4 * n;
    v.lowerOff = new Uint32Array(buf.buffer, buf.byteOffset + o, n); o += 4 * n;
    v.parent = new Int32Array(buf.buffer, buf.byteOffset + o, n); o += 4 * n;
    v.sorted = new Int32Array(buf.buffer, buf.byteOffset + o, ns); o += 4 * ns;
    v.flags = new Uint8Array(buf.buffer, buf.byteOffset + o, n); o += n;
    v.namesAt = o; o += nn;
    v.lowersAt = o; o += nl;
    v.lowersLen = nl;
    if (o > buf.length) return null;
    return v;
  }

  /** (Re)loads volumes.json and any index file that changed on disk. */
  function load() {
    if (!fs) throw new Error('nodejs');
    var dir = dbDir();
    var metas = JSON.parse(fs.readFileSync(dir + '/volumes.json', 'utf8'));
    var out = [];
    metas.forEach(function (m) {
      if (m.enabled === false) return;
      var f = dir + '/vol-' + safeId(m.id) + '.idx';
      var st;
      try { st = fs.statSync(f); } catch (e) { return; }
      var v = cache[f];
      if (!v || v.mtimeMs !== st.mtimeMs) {
        v = parse(fs.readFileSync(f));
        if (!v) return;
        v.mtimeMs = st.mtimeMs;
        cache[f] = v;
      }
      v.meta = m;
      v.name = m.name;
      v.prefix = m.lastMountPath === '/' ? '' : (m.lastMountPath || '');
      out.push(v);
    });
    vols = out;
    return vols;
  }

  function objectCount() { return vols.reduce(function (a, v) { return a + v.sorted.length; }, 0); }

  function fold(s) {
    return Buffer.from(String(s).normalize('NFC').toLowerCase().replace(/̇/g, '').replace(/ı/g, 'i'), 'utf8');
  }

  function cmpAt(v, idx, key, prefixOnly) {
    var b = v.buf, p = v.lowersAt + v.lowerOff[idx];
    for (var k = 0; ; k++) {
      if (prefixOnly && k === key.length) return 0;
      var a = b[p + k], c = k < key.length ? key[k] : 0;
      if (a !== c) return a - c;
      if (a === 0) return 0;
    }
  }

  function lowerBound(v, key) {
    var a = 0, z = v.sorted.length;
    while (a < z) {
      var mid = (a + z) >> 1;
      if (cmpAt(v, v.sorted[mid], key, false) < 0) a = mid + 1; else z = mid;
    }
    return a;
  }

  function findExact(v, key) {
    var out = [];
    for (var i = lowerBound(v, key); i < v.sorted.length && cmpAt(v, v.sorted[i], key, false) === 0; i++) out.push(v.sorted[i]);
    return out;
  }

  function findPrefix(v, key, limit) {
    var out = [];
    for (var i = lowerBound(v, key); i < v.sorted.length && out.length < limit && cmpAt(v, v.sorted[i], key, true) === 0; i++) out.push(v.sorted[i]);
    return out;
  }

  function nameOf(v, i) {
    var s = v.namesAt + v.nameOff[i];
    var e = v.buf.indexOf(0, s);
    return v.buf.toString('utf8', s, e);
  }

  function relPath(v, i) {
    var parts = [];
    while (i >= 0 && !(v.flags[i] & F_ROOT)) { parts.push(nameOf(v, i)); i = v.parent[i]; }
    return parts.length ? '/' + parts.reverse().join('/') : '';
  }

  function fullPath(v, i) { return v.prefix + relPath(v, i); }
  function folderOf(v, i) { var p = v.parent[i]; var s = v.prefix + (p >= 0 ? relPath(v, p) : ''); return s || '/'; }
  function sizeOf(v, i) { return i64(v.buf, v.sizeAt + 8 * i); }
  function mtimeOf(v, i) { return i64(v.buf, v.mtimeAt + 8 * i); }
  function exists(p) { try { fs.statSync(p); return true; } catch (e) { return false; } }

  // ---------- matching (mirrors RelinkService in the app) ----------
  var JUNK_EXT = { ims: 1, pek: 1, cfa: 1, xmp: 1, mcdb: 1, pkf: 1, prmdc: 1, mpgindex: 1, prv: 1, idx: 1, thm: 1, lrv: 1,
                   xml: 1, db: 1, sqlite: 1, ds_store: 1, tmp: 1, part: 1, crdownload: 1, aep: 1, prproj: 1, prel: 1, plist: 1 };
  var JUNK_DIRS = ['/media cache/', '/media cache files/', '/peak files/', '/adobe/common/', '/.trash/', '/.trashes/',
                   '/.fseventsd/', '/.spotlight-v100/', '/caches/'];
  function normPath(p) { return String(p || '').replace(/\\/g, '/'); }
  function extOf(p) { var b = normPath(p).split('/').pop(); var i = b.lastIndexOf('.'); return i > 0 ? b.slice(i + 1).toLowerCase() : ''; }
  function isJunk(p) {
    if (JUNK_EXT[extOf(p)]) return true;
    var l = String(p).toLowerCase() + '/';
    for (var i = 0; i < JUNK_DIRS.length; i++) if (l.indexOf(JUNK_DIRS[i]) >= 0) return true;
    return false;
  }
  function foldComps(p) { return normPath(p).split('/').filter(Boolean).map(function (c) { return fold(c).toString('utf8'); }); }
  function suffixScore(a, b) {
    var i = a.length - 2, j = b.length - 2, n = 0;
    while (i >= 0 && j >= 0 && a[i] === b[j]) { n++; i--; j--; }
    return n;
  }

  function candidates(name, original) {
    var want = extOf(name);
    var key = fold(name);
    var orig = foldComps(original);
    var out = [];
    vols.forEach(function (v) {
      var hits = want ? findExact(v, key) : findPrefix(v, Buffer.concat([key, Buffer.from('.')]), 4000);
      hits.forEach(function (i) {
        if (v.flags[i] & (F_DIR | F_DELETED | F_ROOT)) return;
        var full = fullPath(v, i);
        if (isJunk(full)) return;
        if (want) { if (extOf(full) !== want) return; }
        else {
          var rest = full.split('/').pop().slice(name.length + 1);
          if (!rest || rest.indexOf('.') >= 0) return;
        }
        var folder = folderOf(v, i);
        out.push({ path: full, disk: v.name, online: exists(full), size: sizeOf(v, i), mtime: mtimeOf(v, i),
                   score: suffixScore(orig, foldComps(full)), parent: folder });
      });
    });
    out.sort(function (a, b) {
      if (a.online !== b.online) return a.online ? -1 : 1;
      if (a.score !== b.score) return b.score - a.score;
      return b.mtime - a.mtime;
    });
    return out;
  }

  function dirname(p) { p = normPath(p); var i = p.lastIndexOf('/'); return i > 0 ? p.slice(0, i) : '/'; }

  function resolve(items) {
    var pend = items.map(function (it) {
      var orig = normPath(it.path);
      var base = orig.split('/').pop();
      var name = (base && extOf(base)) ? base : (it.name || '');
      return { id: it.id, orig: orig, origParent: fold(dirname(orig)).toString('utf8'), cands: name ? candidates(name, orig) : [] };
    });
    var folderMap = {};
    pend.forEach(function (p) {
      var on = p.cands.filter(function (c) { return c.online; });
      if (on.length === 1 || (on.length > 1 && on[0].score > on[1].score)) {
        if (!folderMap[p.origParent]) folderMap[p.origParent] = on[0].parent;
      }
    });
    return pend.map(function (p) {
      var on = p.cands.filter(function (c) { return c.online; });
      var r = { id: p.id, candidates: p.cands.slice(0, 12) };
      if (!on.length) {
        if (p.cands.length) { r.status = 'offline'; r.disk = p.cands[0].disk; r.path = p.cands[0].path; }
        else r.status = 'missing';
      } else if (on.length === 1 || on[0].score > on[1].score) {
        r.status = 'found'; r.path = on[0].path;
      } else {
        var target = folderMap[p.origParent];
        var hit = target && on.filter(function (c) { return c.parent === target; })[0];
        if (hit) { r.status = 'found'; r.path = hit.path; }
        else { r.status = 'multiple'; r.path = on[0].path; }
      }
      return r;
    });
  }

  /** Substring search over file names (manual search box). */
  function search(q, ext, limit) {
    var key = fold(q);
    if (!key.length) return [];
    var out = [];
    vols.forEach(function (v) {
      var region = v.buf.subarray(v.lowersAt, v.lowersAt + v.lowersLen);
      var pos = 0, found = 0;
      while (found < limit) {
        pos = region.indexOf(key, pos);
        if (pos < 0) break;
        // entry whose lowered name contains pos (lowerOff is ascending)
        var a = 0, z = v.n - 1;
        while (a < z) { var mid = (a + z + 1) >> 1; if (v.lowerOff[mid] <= pos) a = mid; else z = mid - 1; }
        var i = a;
        var next = i + 1 < v.n ? v.lowerOff[i + 1] : v.lowersLen;
        if (!(v.flags[i] & (F_DIR | F_DELETED | F_ROOT))) {
          var full = fullPath(v, i);
          if (!isJunk(full) && (!ext || extOf(full) === ext)) {
            out.push({ path: full, disk: v.name, online: exists(full), size: sizeOf(v, i), mtime: mtimeOf(v, i) });
            found++;
          }
        }
        pos = Math.max(next, pos + 1);
      }
    });
    return out;
  }

  global.AnindaDB = {
    available: function () { return !!fs; },
    load: load,
    objectCount: objectCount,
    resolve: function (items) { load(); return resolve(items); },
    search: function (q, ext, limit) { load(); return search(q, ext, limit || 300); },
    _fold: fold,
  };
})(typeof window !== 'undefined' ? window : global);
