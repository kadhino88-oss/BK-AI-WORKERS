/* Page operateur /agents.html. Uniquement textContent : aucune donnee n'est injectee comme HTML. */
(function () {
  "use strict";
  var STATES = {
    observe: ["En observation (aucun appel IA)", "ok"], idle: ["En attente", "ok"], dispatching: ["Mission en cours", "ok"],
    waiting_for_capacity: ["En file d'attente", "ok"], starting: ["Démarrage", ""], paused: ["En pause", ""],
    stopped: ["Arrêté", "bad"], offline: ["Plus de signal", "bad"], blocked: ["Bloqué", "bad"], not_started: ["Non démarré", ""]
  };
  var grid = document.getElementById("agents");
  var summary = document.getElementById("summary");

  function el(tag, text, cls) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text !== undefined) e.textContent = String(text);
    return e;
  }

  function when(iso) {
    return iso ? new Date(iso).toLocaleString("fr-CH") : "—";
  }

  function card(a) {
    var s = STATES[a.state] || [a.state, ""];
    var box = el("article");
    var list = el("dl");
    var last = a.lastMission;
    box.appendChild(el("h2", a.name));
    box.appendChild(el("div", a.role, "role"));
    [["État", s[0], s[1]],
     ["Dernier signal", when(a.heartbeat)],
     ["Missions (24 h)", a.missions24h === null ? "Illisible" : a.missions24h],
     ["Dernière mission", last ? last.project + " · " + last.status + " · " + when(last.at) : "—"]
    ].forEach(function (row) {
      list.appendChild(el("dt", row[0]));
      list.appendChild(el("dd", row[1], row[2]));
    });
    box.appendChild(list);
    return box;
  }

  function fail(message) {
    grid.textContent = "";
    summary.textContent = message;
  }

  function load() {
    fetch("/api/admin/portfolio", { credentials: "same-origin", cache: "no-store" }).then(function (r) {
      if (r.status === 401) { fail("Accès réservé : ouvrez « Accès administrateur » sur le site, puis revenez ici."); return null; }
      if (!r.ok) throw new Error(String(r.status));
      return r.json();
    }).then(function (data) {
      if (!data) return;
      grid.textContent = "";
      data.agents.forEach(function (a) { grid.appendChild(card(a)); });
      var up = data.agents.filter(function (a) { return (STATES[a.state] || [])[1] === "ok"; }).length;
      summary.textContent = data.installed
        ? up + " agent(s) actif(s) sur " + data.agents.length + " · relevé du " + when(data.generatedAt)
        : "Le pilote n'est pas installé sur ce serveur.";
    }).catch(function () { fail("État indisponible pour le moment. Nouvel essai dans 15 secondes."); });
  }

  load();
  setInterval(load, 15000);
})();
