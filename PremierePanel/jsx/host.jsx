// Anında Relink — ExtendScript host side for Premiere Pro (PPRO) and After Effects (AEFT).
// Lists offline/missing media and relinks it to paths chosen by the panel.

function aninda_q(s) {
    s = String(s);
    var out = '"';
    for (var i = 0; i < s.length; i++) {
        var c = s.charAt(i), code = s.charCodeAt(i);
        if (c === '"') out += '\\"';
        else if (c === '\\') out += '\\\\';
        else if (c === '\n') out += '\\n';
        else if (c === '\r') out += '\\r';
        else if (c === '\t') out += '\\t';
        else if (code < 32) out += '\\u' + ('0000' + code.toString(16)).slice(-4);
        else out += c;
    }
    return out + '"';
}

function aninda_isMedia(item) {
    if (!item) return false;
    if (item.type !== ProjectItemType.CLIP && item.type !== ProjectItemType.FILE) return false;
    try { if (item.isSequence && item.isSequence()) return false; } catch (e) {}
    return true;
}

function aninda_walk(bin, binPath, cb) {
    if (!bin || !bin.children) return;
    for (var i = 0; i < bin.children.numItems; i++) {
        var c = bin.children[i];
        if (!c) continue;
        if (c.type === ProjectItemType.BIN) {
            aninda_walk(c, binPath ? binPath + ' / ' + c.name : c.name, cb);
        } else if (aninda_isMedia(c)) {
            cb(c, binPath);
        }
    }
}

function aninda_pp_listOffline() {
    try {
        if (!app.project || !app.project.rootItem) return '{"error":"noproject"}';
        var parts = [];
        aninda_walk(app.project.rootItem, '', function (item, binPath) {
            var off = false;
            try { off = item.isOffline(); } catch (e) { off = false; }
            if (!off) return;
            var p = '';
            try { p = item.getMediaPath(); } catch (e2) { p = ''; }
            parts.push('{"id":' + aninda_q(item.nodeId) + ',"name":' + aninda_q(item.name) +
                       ',"path":' + aninda_q(p) + ',"bin":' + aninda_q(binPath) + '}');
        });
        return '{"project":' + aninda_q(app.project.name) + ',"items":[' + parts.join(',') + ']}';
    } catch (err) {
        return '{"error":' + aninda_q(err.toString()) + '}';
    }
}

function aninda_pp_relink(json) {
    var list;
    try { list = eval('(' + json + ')'); } catch (e) { return '{"error":"badjson"}'; }
    var wanted = {};
    for (var i = 0; i < list.length; i++) wanted[list[i].id] = list[i].path;
    var results = [];
    aninda_walk(app.project.rootItem, '', function (item) {
        var id = item.nodeId;
        if (!wanted.hasOwnProperty(id)) return;
        var path = wanted[id];
        var ok = false, msg = '';
        try {
            if (item.canChangeMediaPath()) {
                var r = item.changeMediaPath(path, true);
                var off = true;
                try { off = item.isOffline(); } catch (e3) {}
                ok = (r === true || r === 0 || !off);
            } else {
                msg = 'locked';
            }
        } catch (e2) {
            msg = e2.toString();
        }
        results.push('{"id":' + aninda_q(id) + ',"ok":' + (ok ? 'true' : 'false') + ',"msg":' + aninda_q(msg) + '}');
        delete wanted[id];
    });
    for (var k in wanted) {
        if (wanted.hasOwnProperty(k)) results.push('{"id":' + aninda_q(k) + ',"ok":false,"msg":"notfound"}');
    }
    return '{"results":[' + results.join(',') + ']}';
}



// ---------------- After Effects ----------------

function aninda_isAE() {
    try { return typeof ProjectItemType === 'undefined' && app.project && typeof app.project.numItems !== 'undefined'; } catch (e) { return false; }
}

function aninda_ae_path(item) {
    var p = '';
    try { if (item.file) p = item.file.fsName; } catch (e) {}
    if (!p) { try { if (item.mainSource && item.mainSource.missingFootagePath) p = item.mainSource.missingFootagePath; } catch (e2) {} }
    return p;
}

function aninda_ae_folderPath(item) {
    var parts = [];
    try {
        var f = item.parentFolder;
        while (f && f !== app.project.rootFolder) { parts.unshift(f.name); f = f.parentFolder; }
    } catch (e) {}
    return parts.join(' / ');
}

function aninda_ae_listOffline() {
    try {
        if (!app.project) return '{"error":"noproject"}';
        var parts = [];
        for (var i = 1; i <= app.project.numItems; i++) {
            var it = app.project.item(i);
            if (!(it instanceof FootageItem)) continue;
            if (!it.footageMissing) continue;
            var p = aninda_ae_path(it);
            if (!p) continue; // placeholders / solids without a file
            parts.push('{"id":' + aninda_q(String(it.id)) + ',"name":' + aninda_q(it.name) +
                       ',"path":' + aninda_q(p) + ',"bin":' + aninda_q(aninda_ae_folderPath(it)) + '}');
        }
        var pname = '';
        try { pname = app.project.file ? app.project.file.name : ''; } catch (e) {}
        return '{"project":' + aninda_q(pname) + ',"items":[' + parts.join(',') + ']}';
    } catch (err) {
        return '{"error":' + aninda_q(err.toString()) + '}';
    }
}

function aninda_ae_relink(json) {
    var list;
    try { list = eval('(' + json + ')'); } catch (e) { return '{"error":"badjson"}'; }
    var results = [];
    app.beginUndoGroup('Anında Relink');
    try {
        for (var k = 0; k < list.length; k++) {
            var id = String(list[k].id), path = list[k].path, ok = false, msg = '';
            var item = null;
            try { item = app.project.itemByID(parseInt(id, 10)); } catch (e1) { item = null; }
            if (!item) {
                for (var i = 1; i <= app.project.numItems; i++) {
                    if (String(app.project.item(i).id) === id) { item = app.project.item(i); break; }
                }
            }
            if (!item) { msg = 'notfound'; }
            else {
                try {
                    var f = new File(path);
                    if (!f.exists) { msg = 'nofile'; }
                    else {
                        // image sequences (non-still footage whose file is an image) must stay sequences
                        var seq = false;
                        try { seq = !item.mainSource.isStill && /\.(png|jpe?g|tiff?|exr|dpx|tga|bmp|psd)$/i.test(path); } catch (eS) {}
                        if (seq) item.replaceWithSequence(f, false); else item.replace(f);
                        ok = !item.footageMissing;
                    }
                } catch (e2) { msg = e2.toString(); }
            }
            results.push('{"id":' + aninda_q(id) + ',"ok":' + (ok ? 'true' : 'false') + ',"msg":' + aninda_q(msg) + '}');
        }
    } finally {
        app.endUndoGroup();
    }
    return '{"results":[' + results.join(',') + ']}';
}

// ---------------- dispatch (called by the panel) ----------------

function aninda_host() { return aninda_isAE() ? 'AEFT' : 'PPRO'; }
function aninda_listOffline() { return aninda_isAE() ? aninda_ae_listOffline() : aninda_pp_listOffline(); }
function aninda_relink(json) { return aninda_isAE() ? aninda_ae_relink(json) : aninda_pp_relink(json); }
