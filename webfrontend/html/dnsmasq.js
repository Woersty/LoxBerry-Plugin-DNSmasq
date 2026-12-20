/* DNSmasq plugin UI. Talks to index.cgi (action=load|save|leases|status). */
(function () {
  "use strict";
  var T = window.DM_I18N || {};
  var cfg = null;
  function $(id) { return document.getElementById(id); }
  function tr(key, fallback) { return T[key] !== undefined ? T[key] : (fallback || key); }
  function lines(v) { return String(v || "").split(/[\n,;]+/).map(function (s) { return s.trim(); }).filter(Boolean); }
  function words(v) { return String(v || "").split(/[\s,]+/).filter(Boolean); }

  function call(action, body) {
    var opt = { method: body ? "POST" : "GET", credentials: "same-origin", headers: { "X-Requested-With": "XMLHttpRequest" } };
    if (body) { opt.headers["Content-Type"] = "application/json"; opt.body = JSON.stringify(body); }
    return fetch(window.DM_URL + "?action=" + action + "&_=" + Date.now(), opt).then(function (r) {
      return r.json();
    });
  }

  function el(tag, attrs, text) {
    var e = document.createElement(tag);
    for (var k in (attrs || {})) { e.setAttribute(k, attrs[k]); }
    if (text !== undefined) { e.textContent = text; }
    return e;
  }

  /* ---- Report (errors, rejected lines, messages) ---- */
  function showReport(r, okText) {
    var box = $("dm_report");
    if (!box) { return; }
    box.innerHTML = "";
    if (!r) { box.className = "dm-report"; return; }
    var errors = r.errors || [], rejected = r.rejected || [], msgs = r.messages || [];
    var cls = errors.length ? "err" : (rejected.length || msgs.indexOf("other_dhcp_server") >= 0 ? "warn" : "ok");
    box.className = "dm-report " + cls;
    box.appendChild(el("strong", {}, errors.length ? tr("REPORT_FAILED") : (okText || tr("REPORT_OK"))));
    var ul = el("ul");
    errors.forEach(function (e) {
      var t = tr("ERR_" + e.reason, e.reason) + (e.field ? " [" + e.field + "]" : "") + (e.value ? ": " + e.value : "");
      ul.appendChild(el("li", {}, t));
    });
    rejected.forEach(function (x) {
      var t = tr("REJECTED_LINE") + " " + x.line + ": " + x.text + " (" + tr("ERR_" + x.reason, x.reason) + ")";
      ul.appendChild(el("li", {}, t));
    });
    msgs.forEach(function (m) { if (m === "other_dhcp_server") { ul.appendChild(el("li", {}, tr("MSG_other_dhcp_server"))); } });
    if (ul.childNodes.length) { box.appendChild(ul); }
    box.scrollIntoView({ behavior: "smooth", block: "nearest" });
  }

  /* ---- Dynamic tables ---- */
  function addRow(tableId, cols, values) {
    var tb = $(tableId).tBodies[0];
    var tr_ = el("tr");
    cols.forEach(function (c, i) {
      var td = el("td");
      var inp = el("input", { type: "text", "class": "lb-input", "data-col": c, autocomplete: "off" });
      inp.value = (values && values[c]) || "";
      td.appendChild(inp);
      tr_.appendChild(td);
    });
    var td = el("td");
    var b = el("button", { type: "button", "class": "lb-btn lb-btn-sm", title: tr("BTN_REMOVE") }, "\u2715");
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
  function toggleDhcp() { $("dm_dhcp_fields").style.display = $("f_dhcp_enabled").checked ? "" : "none"; }

  /* ---- Status ---- */
  function refreshStatus() {
    call("status").then(function (s) {
      var b = $("dm_status");
      if (!b) { return; }
      b.className = "dm-badge " + (s.active ? "on" : "off");
      b.textContent = s.active ? tr("STATUS_RUNNING") : tr("STATUS_STOPPED");
    }).catch(function () {});
  }

  function busy(on) {
    ["dm_save", "dm_stop"].forEach(function (id) { if ($(id)) { $(id).disabled = on; } });
  }
  function run(promise, okText) {
    busy(true);
    return promise.then(function (r) { showReport(r.report || r, okText); refreshStatus(); })
      .catch(function () { showReport({ errors: [{ reason: "request_failed" }] }); })
      .then(function () { busy(false); });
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
    }).catch(function () { $("dm_leases_info").textContent = tr("ERR_request_failed"); });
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
      if (d.report && ((d.report.rejected || []).length || (d.report.errors || []).length)) { showReport(d.report, tr("REPORT_LAST")); }
      if (d.migrated) { showReport({ messages: [] }, tr("MSG_MIGRATED")); }
    });
    refreshStatus();
    setInterval(refreshStatus, 15000);
    $("f_dhcp_enabled").addEventListener("change", toggleDhcp);
    $("dm_add_static").addEventListener("click", function () { addRow("dm_static", STATIC_COLS); });
    $("dm_add_host").addEventListener("click", function () { addRow("dm_hosts", HOST_COLS); });
    $("dm_save").addEventListener("click", function () { run(call("save", { config: fromForm() }), tr("REPORT_SAVED")); });
    $("dm_stop").addEventListener("click", function () {
      if (window.confirm(tr("CONFIRM_STOP"))) { $("f_enabled").checked = false; run(call("save", { config: fromForm() }), tr("REPORT_STOPPED")); }
    });
  }
  if (document.readyState === "loading") { document.addEventListener("DOMContentLoaded", init); } else { init(); }
})();
