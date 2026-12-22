/* DNSmasq plugin UI. Talks to index.cgi. */
(function () {
  "use strict";
  var T = window.DM_I18N || {};
  var cfg = null;
  var status = null;
  var busy = true;
  function $(id) { return document.getElementById(id); }
  function tr(key, fallback) { return T[key] !== undefined ? T[key] : (fallback || key); }
  function lines(v) { return String(v || "").split(/[\n,;]+/).map(function (s) { return s.trim(); }).filter(Boolean); }
  function words(v) { return String(v || "").split(/[\s,]+/).filter(Boolean); }

  function call(action, body) {
    var opt = { method: body ? "POST" : "GET", credentials: "same-origin", headers: { "X-Requested-With": "XMLHttpRequest" } };
    if (body) { opt.headers["Content-Type"] = "application/json"; opt.body = JSON.stringify(body); }
    return fetch(window.DM_URL + "?action=" + action + "&_=" + Date.now(), opt).then(function (r) {
      return r.json().catch(function () { return null; }).then(function (data) {
        if (data && data.error === "internal_error") { throw new Error("internal_error"); }
        if (!r.ok) {
          var e = new Error("http_error");
          e.status = r.status;
          throw e;
        }
        if (!data || typeof data !== "object" || Array.isArray(data)) { throw new Error("unexpected_response"); }
        if (data.error) { throw new Error("request_failed"); }
        return data;
      });
    }, function () {
      throw new Error("server_unreachable");
    });
  }

  function requestReason(e) {
    return ["internal_error", "http_error", "unexpected_response", "server_unreachable"].indexOf(e.message) >= 0 ? e.message : "request_failed";
  }
  function requestError(e) { return tr("ERR_" + requestReason(e)) + (e.status ? " (HTTP " + e.status + ")" : ""); }

  function el(tag, attrs, text) {
    var e = document.createElement(tag);
    for (var k in (attrs || {})) { e.setAttribute(k, attrs[k]); }
    if (text !== undefined) { e.textContent = text; }
    return e;
  }

  /* ---- Report (errors, rejected lines, messages) ---- */
  var NOTICES = ["other_dhcp_server", "dhcp_probe_unavailable"];
  function hasNotice(r) { return (r.messages || []).some(function (m) { return NOTICES.indexOf(m) >= 0; }); }
  function showReport(r, okText, errorText) {
    var box = $("dm_report");
    if (!box) { return; }
    box.innerHTML = "";
    if (!r) { box.className = "dm-report"; return; }
    var errors = r.errors || [], rejected = r.rejected || [], msgs = r.messages || [];
    var cls = errors.length ? "err" : (rejected.length || hasNotice(r) ? "warn" : "ok");
    box.className = "dm-report " + cls;
    box.appendChild(el("strong", {}, errors.length ? (errorText || tr("REPORT_FAILED")) : (okText || tr("REPORT_OK"))));
    var ul = el("ul");
    errors.forEach(function (e) {
      var t = tr("ERR_" + e.reason, e.reason) + (e.field ? " [" + e.field + "]" : "") + (e.value ? ": " + e.value : "");
      ul.appendChild(el("li", {}, t));
    });
    rejected.forEach(function (x) {
      var t = tr("REJECTED_LINE") + " " + x.line + ": " + x.text + " (" + tr("ERR_" + x.reason, x.reason) + ")";
      ul.appendChild(el("li", {}, t));
    });
    msgs.forEach(function (m) {
      if (NOTICES.indexOf(m) >= 0) { ul.appendChild(el("li", {}, tr("MSG_" + m))); }
    });
    if (ul.childNodes.length) { box.appendChild(ul); }
    box.scrollIntoView({ behavior: "smooth", block: "nearest" });
  }

  /* ---- Dynamic tables ---- */
  function addRow(tableId, cols, values) {
    var table = $(tableId);
    var tb = table.tBodies[0];
    var tr_ = el("tr");
    cols.forEach(function (c, i) {
      var td = el("td");
      var inp = el("input", { type: "text", "class": "lb-input", "data-col": c, autocomplete: "off" });
      inp.value = (values && values[c]) || "";
      var label = el("label", { "class": "dm-cell-label" });
      label.appendChild(el("span", { "class": "dm-cell-caption" }, table.tHead.rows[0].cells[i].textContent));
      label.appendChild(inp);
      td.appendChild(label);
      tr_.appendChild(td);
    });
    var td = el("td");
    var b = el("button", { type: "button", "class": "lb-btn lb-btn-sm", "aria-label": tr("BTN_REMOVE"), title: tr("BTN_REMOVE") }, "\u2715");
    b.addEventListener("click", function () { tb.removeChild(tr_); });
    td.appendChild(b);
    tr_.appendChild(td);
    tb.appendChild(tr_);
  }
  function readRows(tableId) {
    var out = [];
    Array.prototype.forEach.call($(tableId).tBodies[0].rows, function (row) {
      var o = {}, any = false;
      Array.prototype.forEach.call(row.querySelectorAll("input[data-col]"), function (i) {
        o[i.getAttribute("data-col")] = i.value.trim();
        if (i.value.trim() !== "") { any = true; }
      });
      if (any) { out.push(o); }
    });
    return out;
  }
  var STATIC_COLS = ["mac", "ip", "name", "lease_time"], HOST_COLS = ["ip", "names"];

  /* ---- Form <-> config ---- */
  var FLAGS = ["no_hosts", "no_resolv", "no_poll", "bogus_priv", "domain_needed", "expand_hosts", "log_queries"];
  function toForm(c) {
    $("f_enabled").checked = !!c.MAIN.enabled;
    $("f_domain").value = c.DNS.domain || "";
    $("f_local_domain").checked = !!c.DNS.local_domain;
    $("f_upstream").value = (c.DNS.upstream || []).join("\n");
    $("f_interfaces").value = (c.DNS.interfaces || []).join(" ");
    $("f_cache_size").value = c.DNS.cache_size || "";
    FLAGS.forEach(function (f) { $("f_" + f).checked = !!c.DNS[f]; });
    $("f_dhcp_enabled").checked = !!c.DHCP.enabled;
    $("f_range_start").value = c.DHCP.range_start || "";
    $("f_range_end").value = c.DHCP.range_end || "";
    $("f_lease_time").value = c.DHCP.lease_time || "";
    $("f_router").value = c.DHCP.router || "";
    $("f_dns_servers").value = (c.DHCP.dns_servers || []).join("\n");
    $("f_ntp_servers").value = (c.DHCP.ntp_servers || []).join("\n");
    $("f_authoritative").checked = !!c.DHCP.authoritative;
    $("dm_static").tBodies[0].innerHTML = "";
    (c.DHCP.static || []).forEach(function (r) { addRow("dm_static", STATIC_COLS, r); });
    $("dm_hosts").tBodies[0].innerHTML = "";
    (c.HOSTS || []).forEach(function (r) { addRow("dm_hosts", HOST_COLS, r); });
    $("f_extra").value = c.EXTRA || "";
    toggleDhcp();
  }
  function fromForm() {
    var c = JSON.parse(JSON.stringify(cfg));
    c.MAIN.enabled = $("f_enabled").checked;
    c.DNS.domain = $("f_domain").value.trim();
    c.DNS.local_domain = $("f_local_domain").checked;
    c.DNS.upstream = lines($("f_upstream").value);
    c.DNS.interfaces = words($("f_interfaces").value);
    c.DNS.cache_size = $("f_cache_size").value.trim();
    FLAGS.forEach(function (f) { c.DNS[f] = $("f_" + f).checked; });
    c.DHCP.enabled = $("f_dhcp_enabled").checked;
    c.DHCP.range_start = $("f_range_start").value.trim();
    c.DHCP.range_end = $("f_range_end").value.trim();
    c.DHCP.lease_time = $("f_lease_time").value.trim();
    c.DHCP.router = $("f_router").value.trim();
    c.DHCP.dns_servers = lines($("f_dns_servers").value);
    c.DHCP.ntp_servers = lines($("f_ntp_servers").value);
    c.DHCP.authoritative = $("f_authoritative").checked;
    c.DHCP.static = readRows("dm_static");
    c.HOSTS = readRows("dm_hosts");
    c.EXTRA = $("f_extra").value;
    return c;
  }
  function toggleDhcp() { $("dm_dhcp_fields").hidden = !$("f_dhcp_enabled").checked; }

  /* ---- Files of others in /etc/dnsmasq.d (read only) ---- */
  function showOthers(files) {
    var box = $("dm_others_list");
    box.innerHTML = "";
    $("dm_others").hidden = !(files && files.length);
    (files || []).forEach(function (f) {
      var d = el("details");
      d.appendChild(el("summary", {}, f.name + (f.active ? "" : " (" + tr("OTHER_NOT_READ") + ")")));
      d.appendChild(el("pre", {}, f.readable ? f.text + (f.truncated ? "\n..." : "") : tr("OTHER_UNREADABLE")));
      box.appendChild(d);
    });
  }

  /* ---- Warnings before stopping dnsmasq ---- */
  function foreignWarnings(s) {
    var names = (s && s.foreign_active) || [];
    var out = [];
    if (names.length) { out.push(tr("WARN_FOREIGN") + " (" + names.join(", ") + ")"); }
    if (names.indexOf("weather4lox.conf") >= 0) { out.push(tr("WARN_WEATHER4LOX")); }
    return out;
  }
  // uses the saved settings, not what is typed in the form
  function servesDhcp() {
    return !!(cfg && cfg.MAIN.enabled && (cfg.DHCP.enabled || /^\s*dhcp-range\s*=/m.test(cfg.EXTRA || "")));
  }
  function stopQuestion() {
    var parts = [tr("CONFIRM_STOP")];
    if (servesDhcp()) { parts.push(tr("CONFIRM_STOP_DHCP")); }
    return parts.concat(foreignWarnings(status)).join("\n\n");
  }
  function confirmStop() {
    busy = true;
    updateButtons();
    // files of others may have changed since the last status update
    refreshStatus().then(function () {
      busy = false;
      updateButtons();
      if (status && status.active && window.confirm(stopQuestion())) { run("stop", {}, tr("REPORT_STOPPED"), tr("REPORT_SERVICE_FAILED")); }
    });
  }

  /* ---- Status ---- */
  var statusRequest = 0;
  function refreshStatus() {
    var request = ++statusRequest;
    return call("status").then(function (s) {
      if (request !== statusRequest) { return; }
      status = s;
      var b = $("dm_status");
      b.className = "dm-badge " + (s.active ? "on" : "off");
      b.textContent = s.active ? tr("STATUS_RUNNING") : tr("STATUS_STOPPED");
      $("dm_autostart").textContent = tr("AUTOSTART_" + s.autostart, s.autostart || tr("STATUS_UNKNOWN"));
      $("dm_plugin_config").textContent = tr(s.legacy_config ? "CONFIG_LEGACY" : s.plugin_config ? "CONFIG_INSTALLED" : "CONFIG_ABSENT");
      $("dm_last_apply").textContent = s.last_apply ?
        tr(s.last_apply.ok ? "REPORT_OK" : "LAST_APPLY_FAILED") + " · " + new Date(s.last_apply.time * 1000).toLocaleString() : "—";
      var warnings = foreignWarnings(s);
      $("dm_foreign").textContent = warnings.join(" ");
      $("dm_foreign").hidden = !warnings.length;
      $("dm_legacy").textContent = tr("ERR_legacy_config_present");
      $("dm_legacy").hidden = !s.legacy_config;
      updateButtons();
    }).catch(function (e) {
      if (request !== statusRequest) { return; }
      status = null;
      var b = $("dm_status");
      b.className = "dm-badge";
      b.textContent = requestError(e);
      ["dm_autostart", "dm_plugin_config", "dm_last_apply"].forEach(function (id) { $(id).textContent = "—"; });
      $("dm_foreign").hidden = $("dm_legacy").hidden = true;
      updateButtons();
    });
  }

  function updateButtons() {
    $("dm_save").disabled = $("dm_reset").disabled = busy || !cfg;
    $("dm_stop").disabled = busy || !status || !status.active;
    $("dm_restart").disabled = busy || !status || status.legacy_config;
    if (status) { $("dm_restart").textContent = tr(status.active ? "BTN_RESTART" : "BTN_START"); }
  }
  function run(action, body, okText, errorText) {
    busy = true;
    updateButtons();
    return call(action, body).then(function (r) {
      if (!r.report) { throw new Error("unexpected_response"); }
      if (r.config) {
        cfg = r.config;
        if (action === "reset") { toForm(cfg); }
      }
      showReport(r.report, okText, errorText);
    })
      .catch(function (e) {
        showReport({ errors: [{ reason: requestReason(e), value: e.status ? "HTTP " + e.status : "" }] }, null, tr("REPORT_UNCONFIRMED"));
      })
      .then(refreshStatus)
      .then(function () { busy = false; updateButtons(); });
  }

  /* ---- Leases ---- */
  function ipKey(ip) { return ip.split(".").reduce(function (a, o) { return a * 256 + (parseInt(o, 10) || 0); }, 0); }
  function loadLeases() {
    call("leases").then(function (d) {
      var tb = $("dm_leases").tBodies[0];
      tb.innerHTML = "";
      var list = d.leases || [];
      if (d.sort_by_ip) { list.sort(function (a, b) { return ipKey(a.ip) - ipKey(b.ip); }); }
      list.forEach(function (l) {
        var row = el("tr");
        var exp = l.expires === 0 ? tr("LEASE_INFINITE") : new Date(l.expires * 1000).toLocaleString();
        [l.ip, l.mac, l.name || "-", exp].forEach(function (v) { row.appendChild(el("td", {}, v)); });
        tb.appendChild(row);
      });
      $("dm_leases_info").textContent = list.length + " " + tr("LEASES_FOUND") + (d.available ? "" : " (" + tr("LEASES_UNAVAILABLE") + ")");
    }).catch(function (e) { $("dm_leases_info").textContent = requestError(e); });
  }

  /* ---- Start ---- */
  function init() {
    if (window.DM_FORM === "leases") {
      $("dm_leases_reload").addEventListener("click", loadLeases);
      loadLeases();
      setInterval(loadLeases, 20000);
      return;
    }
    if (window.DM_FORM !== "main") { return; }
    call("load").then(function (d) {
      cfg = d.config;
      toForm(cfg);
      showOthers(d.others);
      if (d.report && ((d.report.rejected || []).length || (d.report.errors || []).length || hasNotice(d.report))) { showReport(d.report, tr("REPORT_LAST")); }
      else if (d.migrated) { showReport({ messages: [] }, tr("MSG_MIGRATED")); }
    }).catch(function (e) {
      var box = $("dm_report");
      box.className = "dm-report err";
      box.textContent = requestError(e);
    }).then(function () {
      busy = false;
      updateButtons();
    });
    refreshStatus();
    setInterval(refreshStatus, 15000);
    $("f_dhcp_enabled").addEventListener("change", toggleDhcp);
    $("dm_add_static").addEventListener("click", function () { addRow("dm_static", STATIC_COLS); });
    $("dm_add_host").addEventListener("click", function () { addRow("dm_hosts", HOST_COLS); });
    $("dm_save").addEventListener("click", function () {
      var config = fromForm();
      run("save", { config: config }, tr(config.MAIN.enabled ? "REPORT_SAVED" : "REPORT_DEACTIVATED"));
    });
    $("dm_stop").addEventListener("click", confirmStop);
    $("dm_restart").addEventListener("click", function () {
      run("restart", {}, tr(status.active ? "REPORT_RESTARTED" : "REPORT_STARTED"), tr("REPORT_SERVICE_FAILED"));
    });
    $("dm_reset").addEventListener("click", function () {
      if (window.confirm(tr("CONFIRM_RESET"))) { run("reset", {}, tr("REPORT_RESET")); }
    });
  }
  if (document.readyState === "loading") { document.addEventListener("DOMContentLoaded", init); } else { init(); }
})();
