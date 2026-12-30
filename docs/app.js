(() => {
  const MACRO_TYPES = new Set([
    "MUNICIPIO",
    "CUADRANTES",
    "ALIADOS COMERCIALES",
    "SOCIOS ESTRATEGICOS",
    "HUB"
  ]);

  let report = null;
  let currentView = "states"; // "states" | "state-projects" | "projects"
  let selectedState = null;
  let searchQuery = "";
  let enabledRegionTypes = new Set();
  let currentModalExportRows = [];
  let currentModalExportName = "reporte.csv";

  const el = (id) => document.getElementById(id);

  function fmtNum(val) {
    if (val === null || val === undefined) return "—";
    return Number(val).toLocaleString("es-VE");
  }

  function escapeHtml(str) {
    return String(str ?? "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function downloadCsv(filename, headers, rows) {
    const csvLines = [
      headers.map((h) => `"${String(h).replace(/"/g, '""')}"`).join(","),
      ...rows.map((r) =>
        r.map((cell) => `"${String(cell ?? "").replace(/"/g, '""')}"`).join(",")
      )
    ];
    const blob = new Blob(["\uFEFF" + csvLines.join("\r\n")], {
      type: "text/csv;charset=utf-8;"
    });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    URL.revokeObjectURL(url);
  }

  async function loadReport() {
    if (window.OZMAP_REPORT) {
      report = window.OZMAP_REPORT;
      initApp();
      return;
    }
    try {
      const res = await fetch("data/report.json");
      if (!res.ok) throw new Error("HTTP " + res.status);
      report = await res.json();
      initApp();
    } catch (err) {
      el("contentArea").innerHTML = `
        <div class="empty-state">
          <h3>No se encontró data/report.json</h3>
          <p>Ejecuta primero el script de sincronización segura para generar el snapshot.</p>
        </div>
      `;
    }
  }

  function getFilteredRegions(project) {
    if (!project.regions || !project.regions.length) return [];
    return project.regions.filter((r) => {
      const tName = r.regionTypeName || "Sin tipo";
      return enabledRegionTypes.has(tName);
    });
  }

  function groupProjectsByState(projects) {
    const map = new Map();
    for (const p of projects) {
      const st = p.state || "OTROS";
      if (!map.has(st)) {
        map.set(st, {
          state: st,
          projects: [],
          enrichedCount: 0,
          hp: 0,
          hasHp: false,
          condominios: 0,
          regionsCount: 0
        });
      }
      const g = map.get(st);
      g.projects.push(p);
      if (p.enriched) g.enrichedCount++;
      if (typeof p.hp === "number") {
        g.hp += p.hp;
        g.hasHp = true;
      }
      if (typeof p.condominios === "number") {
        g.condominios += p.condominios;
      }
      g.regionsCount += getFilteredRegions(p).length;
    }
    return Array.from(map.values()).sort(
      (a, b) => b.projects.length - a.projects.length || a.state.localeCompare(b.state)
    );
  }

  function initRegionTypeFilters() {
    const types = (report.regionTypes || []).map((t) => t.name);
    const uniqueTypes = Array.from(new Set(types)).sort((a, b) => a.localeCompare(b));

    enabledRegionTypes = new Set(uniqueTypes.filter((t) => !MACRO_TYPES.has(t)));

    const container = el("regionTypeFilters");
    container.innerHTML = uniqueTypes
      .map((t) => {
        const isMacro = MACRO_TYPES.has(t);
        const checked = enabledRegionTypes.has(t) ? "checked" : "";
        return `
          <label class="rt-option ${isMacro ? "macro" : ""}">
            <input type="checkbox" value="${escapeHtml(t)}" ${checked} />
            <span>${escapeHtml(t)}${isMacro ? " (macro)" : ""}</span>
          </label>
        `;
      })
      .join("");

    container.querySelectorAll("input[type='checkbox']").forEach((cb) => {
      cb.addEventListener("change", () => {
        if (cb.checked) enabledRegionTypes.add(cb.value);
        else enabledRegionTypes.delete(cb.value);
        render();
      });
    });

    el("btnSelectSectorTypes").onclick = () => {
      enabledRegionTypes = new Set(uniqueTypes.filter((t) => !MACRO_TYPES.has(t)));
      syncCheckboxes();
      render();
    };

    el("btnSelectAllTypes").onclick = () => {
      enabledRegionTypes = new Set(uniqueTypes);
      syncCheckboxes();
      render();
    };

    function syncCheckboxes() {
      container.querySelectorAll("input[type='checkbox']").forEach((cb) => {
        cb.checked = enabledRegionTypes.has(cb.value);
      });
    }
  }

  function initApp() {
    const generated = report.generatedAt
      ? new Date(report.generatedAt).toLocaleString("es-VE")
      : "—";
    el("syncDate").textContent = generated;

    const states = groupProjectsByState(report.projects || []);
    el("badgeStates").textContent = states.length;
    el("badgeProjects").textContent = (report.projects || []).length;

    initRegionTypeFilters();

    el("navStates").onclick = () => {
      currentView = "states";
      selectedState = null;
      render();
    };

    el("navProjects").onclick = () => {
      currentView = "projects";
      selectedState = null;
      render();
    };

    el("crumbHome").onclick = () => {
      currentView = "states";
      selectedState = null;
      render();
    };

    const searchInput = el("searchInput");
    searchInput.addEventListener("input", () => {
      searchQuery = searchInput.value.trim().toLowerCase();
      el("clearSearch").classList.toggle("hidden", !searchQuery);
      render();
    });

    el("clearSearch").onclick = () => {
      searchInput.value = "";
      searchQuery = "";
      el("clearSearch").classList.add("hidden");
      render();
    };

    el("btnCloseModal").onclick = closeModal;
    el("detailModal").addEventListener("click", (e) => {
      if (e.target === el("detailModal")) closeModal();
    });
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape") closeModal();
    });

    el("btnExportGlobal").onclick = () => {
      const rows = (report.projects || []).map((p) => [
        p.state,
        p.name,
        p.id,
        p.hp ?? "",
        p.condominios ?? "",
        getFilteredRegions(p).length,
        p.enriched ? "Sincronizado" : "Pendiente"
      ]);
      downloadCsv(
        "fibex_relevamiento_proyectos.csv",
        ["ESTADO", "PROYECTO", "OZMAP_ID", "HP (PROSPECTOS)", "CONDOMINIOS", "ZONAS_SECTOR", "ESTADO_SYNC"],
        rows
      );
    };

    el("btnExportModal").onclick = () => {
      if (!currentModalExportRows.length) return;
      const [headers, ...rows] = currentModalExportRows;
      downloadCsv(currentModalExportName, headers, rows);
    };

    el("modalFilterInput").addEventListener("input", (e) => {
      const q = e.target.value.trim().toLowerCase();
      el("modalTableBody").querySelectorAll("tr").forEach((tr) => {
        tr.style.display = tr.textContent.toLowerCase().includes(q) ? "" : "none";
      });
    });

    render();
  }

  function updateNavAndBreadcrumbs() {
    el("navStates").classList.toggle("active", currentView === "states" || currentView === "state-projects");
    el("navProjects").classList.toggle("active", currentView === "projects");

    const showState = currentView === "state-projects" && selectedState;
    el("crumbSep").classList.toggle("hidden", !showState);
    el("crumbState").classList.toggle("hidden", !showState);
    if (showState) el("crumbState").textContent = selectedState;
    el("stateBanner").classList.toggle("hidden", !showState);
  }

  function updateKpis(scopeProjects, statesCount) {
    const totalCondos = scopeProjects.reduce((acc, p) => acc + (p.condominios || 0), 0);
    const hasHp = scopeProjects.some((p) => typeof p.hp === "number");
    const totalHp = scopeProjects.reduce((acc, p) => acc + (p.hp || 0), 0);
    const enrichedCount = scopeProjects.filter((p) => p.enriched).length;

    if (currentView === "state-projects" && selectedState) {
      el("kpi1Label").textContent = "Estado seleccionado";
      el("kpi1Value").textContent = selectedState;
      el("kpi1Value").style.fontSize = "20px";
    } else {
      el("kpi1Label").textContent = "Estados / Grupos";
      el("kpi1Value").textContent = fmtNum(statesCount);
      el("kpi1Value").style.fontSize = "28px";
    }

    el("kpi2Label").textContent = "Proyectos";
    el("kpi2Value").textContent = fmtNum(scopeProjects.length);

    el("kpiHpValue").textContent = hasHp ? fmtNum(totalHp) : "Pendiente";
    el("kpiHpSub").textContent = hasHp
      ? "Prospectos asignados por polígono"
      : `Global OZmap: ${fmtNum(report.globalProspectsTotal)} (sync semanal)`;

    el("kpiCondoValue").textContent = fmtNum(totalCondos);
    el("kpiCondoSub").textContent = `${enrichedCount} de ${scopeProjects.length} proyectos con detalle`;
  }

  function render() {
    updateNavAndBreadcrumbs();
    const allProjects = report.projects || [];
    const allStates = groupProjectsByState(allProjects);

    if (currentView === "states") {
      const filteredStates = allStates.filter((s) => {
        if (!searchQuery) return true;
        if (s.state.toLowerCase().includes(searchQuery)) return true;
        return s.projects.some((p) => p.name.toLowerCase().includes(searchQuery));
      });

      updateKpis(allProjects, allStates.length);

      if (!filteredStates.length) {
        el("contentArea").innerHTML = `<div class="empty-state">No se encontraron estados para "${escapeHtml(searchQuery)}".</div>`;
        return;
      }

      el("contentArea").innerHTML = `
        <div class="states-grid">
          ${filteredStates
            .map(
              (s) => `
            <div class="state-card" data-state="${escapeHtml(s.state)}">
              <div class="state-card-top">
                <div class="state-name">${escapeHtml(s.state)}</div>
                <span class="project-count-badge">${s.projects.length} proyectos</span>
              </div>
              <div class="state-metrics">
                <span>HP: <strong>${s.hasHp ? fmtNum(s.hp) : "—"}</strong></span>
                <span>Condominios: <strong>${fmtNum(s.condominios)}</strong></span>
                <span>Zonas: <strong>${fmtNum(s.regionsCount)}</strong></span>
              </div>
            </div>
          `
            )
            .join("")}
        </div>
      `;

      el("contentArea").querySelectorAll(".state-card").forEach((card) => {
        card.onclick = () => {
          selectedState = card.dataset.state;
          currentView = "state-projects";
          render();
        };
      });
      return;
    }

    const targetProjects =
      currentView === "state-projects" && selectedState
        ? allProjects.filter((p) => p.state === selectedState)
        : allProjects;

    const filteredProjects = targetProjects.filter((p) => {
      if (!searchQuery) return true;
      if (p.name.toLowerCase().includes(searchQuery)) return true;
      if ((p.state || "").toLowerCase().includes(searchQuery)) return true;
      return (p.regions || []).some((r) => r.name.toLowerCase().includes(searchQuery));
    });

    updateKpis(targetProjects, allStates.length);

    if (currentView === "state-projects" && selectedState) {
      el("stateBannerTitle").textContent = selectedState;
      el("stateBannerSub").textContent = `${targetProjects.length} proyectos en este estado`;
      el("btnViewStateSummary").onclick = () => openStateModal(selectedState, targetProjects);
      el("btnExportState").onclick = () => {
        const rows = targetProjects.map((p) => [
          p.state,
          p.name,
          p.id,
          p.hp ?? "",
          p.condominios ?? "",
          getFilteredRegions(p).length
        ]);
        downloadCsv(
          `fibex_${selectedState.toLowerCase().replace(/\s+/g, "_")}.csv`,
          ["ESTADO", "PROYECTO", "OZMAP_ID", "HP (PROSPECTOS)", "CONDOMINIOS", "ZONAS_SECTOR"],
          rows
        );
      };
    }

    if (!filteredProjects.length) {
      el("contentArea").innerHTML = `<div class="empty-state">No se encontraron proyectos para "${escapeHtml(searchQuery)}".</div>`;
      return;
    }

    el("contentArea").innerHTML = `
      <div class="projects-list">
        ${filteredProjects
          .map((p) => {
            const zonas = getFilteredRegions(p).length;
            return `
              <div class="project-row" data-id="${escapeHtml(p.id)}">
                <div class="project-logo">FIBEX</div>
                <div class="project-info">
                  <div class="project-name">${escapeHtml(p.name)}</div>
                  <div class="project-meta">${escapeHtml(p.state)} · ID: ${escapeHtml(p.id)}</div>
                </div>
                <div class="project-stats">
                  <span class="stat-pill">HP: <strong>${p.hp !== null && p.hp !== undefined ? fmtNum(p.hp) : "—"}</strong></span>
                  <span class="stat-pill">Condominios: <strong>${p.enriched ? fmtNum(p.condominios) : "—"}</strong></span>
                  <span class="stat-pill">Zonas: <strong>${p.enriched ? fmtNum(zonas) : "—"}</strong></span>
                </div>
              </div>
            `;
          })
          .join("")}
      </div>
    `;

    el("contentArea").querySelectorAll(".project-row").forEach((row) => {
      row.onclick = () => {
        const proj = allProjects.find((x) => x.id === row.dataset.id);
        if (proj) openProjectModal(proj);
      };
    });
  }

  function openProjectModal(project) {
    const regions = getFilteredRegions(project);
    el("modalBadge").textContent = `PROYECTO · ${project.state}`;
    el("modalTitle").textContent = project.name;
    el("modalSubtitle").textContent = `OZmap ID: ${project.id} · Coordenadas centro: ${project.lat ?? "—"}, ${project.lng ?? "—"}`;
    el("modalFilterInput").value = "";

    el("modalKpis").innerHTML = `
      <div class="modal-kpi">
        <div class="modal-kpi-label">HP (Prospectos)</div>
        <div class="modal-kpi-val">${project.hp !== null && project.hp !== undefined ? fmtNum(project.hp) : "Pendiente"}</div>
      </div>
      <div class="modal-kpi">
        <div class="modal-kpi-label">Condominios</div>
        <div class="modal-kpi-val">${project.enriched ? fmtNum(project.condominios) : "—"}</div>
      </div>
      <div class="modal-kpi">
        <div class="modal-kpi-label">Zonas / Sectores</div>
        <div class="modal-kpi-val">${project.enriched ? fmtNum(regions.length) : "—"}</div>
      </div>
      <div class="modal-kpi">
        <div class="modal-kpi-label">Postes / Otros</div>
        <div class="modal-kpi-val">Fase 2</div>
      </div>
    `;

    const notice = el("modalNotice");
    if (!project.enriched) {
      notice.classList.remove("hidden");
      notice.textContent =
        "Este proyecto aún no fue incluido en el snapshot de prueba inicial. Cuando ejecutes la sincronización completa semanal, aquí verás automáticamente sus Zonas, HP (Prospectos) y Condominios.";
    } else if (project.hp === null || project.hp === undefined) {
      notice.classList.remove("hidden");
      notice.textContent =
        "Los Condominios y Zonas son datos reales de OZmap. El conteo de HP (Prospectos) se llena al ejecutar el sincronizador semanal en horario no laboral para proteger el servidor de Fibex.";
    } else {
      notice.classList.add("hidden");
    }

    el("modalTableTitle").textContent = `Zonas / Regiones (${regions.length} visibles según filtro de tipos)`;
    el("modalTableHead").innerHTML = `
      <tr>
        <th>ZONA (OZMAP)</th>
        <th>TIPO DE REGIÓN</th>
        <th class="num">HP (PROSPECTOS)</th>
        <th class="num">CONDOMINIOS</th>
      </tr>
    `;

    if (!regions.length) {
      el("modalTableBody").innerHTML = `
        <tr><td colspan="4" style="text-align:center;color:#64748b;padding:20px;">
          No hay regiones visibles con los tipos seleccionados en la barra lateral.
        </td></tr>
      `;
    } else {
      el("modalTableBody").innerHTML = regions
        .map((r) => {
          const isMacro = MACRO_TYPES.has(r.regionTypeName);
          return `
            <tr>
              <td>${escapeHtml(r.name)}</td>
              <td><span class="type-tag ${isMacro ? "macro" : ""}">${escapeHtml(r.regionTypeName || "Sin tipo")}</span></td>
              <td class="num">${r.hp !== null && r.hp !== undefined ? fmtNum(r.hp) : "—"}</td>
              <td class="num">${r.condominios !== null && r.condominios !== undefined ? fmtNum(r.condominios) : "—"}</td>
            </tr>
          `;
        })
        .join("");
    }

    currentModalExportName = `proyecto_${project.name.toLowerCase().replace(/[^a-z0-9]+/g, "_")}.csv`;
    currentModalExportRows = [
      ["ESTADO", "PROYECTO", "ZONA (OZMAP)", "TIPO_REGION", "HP", "CONDOMINIOS"],
      ...regions.map((r) => [
        project.state,
        project.name,
        r.name,
        r.regionTypeName || "",
        r.hp ?? "",
        r.condominios ?? ""
      ])
    ];

    el("detailModal").classList.remove("hidden");
  }

  function openStateModal(stateName, projects) {
    const totalCondos = projects.reduce((acc, p) => acc + (p.condominios || 0), 0);
    const hasHp = projects.some((p) => typeof p.hp === "number");
    const totalHp = projects.reduce((acc, p) => acc + (p.hp || 0), 0);
    const totalZonas = projects.reduce((acc, p) => acc + getFilteredRegions(p).length, 0);

    el("modalBadge").textContent = "CONSOLIDADO DE ESTADO";
    el("modalTitle").textContent = stateName;
    el("modalSubtitle").textContent = `Resumen consolidado de ${projects.length} proyectos`;
    el("modalFilterInput").value = "";

    el("modalKpis").innerHTML = `
      <div class="modal-kpi">
        <div class="modal-kpi-label">Proyectos</div>
        <div class="modal-kpi-val">${fmtNum(projects.length)}</div>
      </div>
      <div class="modal-kpi">
        <div class="modal-kpi-label">HP Total (Prospectos)</div>
        <div class="modal-kpi-val">${hasHp ? fmtNum(totalHp) : "Pendiente"}</div>
      </div>
      <div class="modal-kpi">
        <div class="modal-kpi-label">Condominios Total</div>
        <div class="modal-kpi-val">${fmtNum(totalCondos)}</div>
      </div>
      <div class="modal-kpi">
        <div class="modal-kpi-label">Zonas / Sectores</div>
        <div class="modal-kpi-val">${fmtNum(totalZonas)}</div>
      </div>
    `;

    el("modalNotice").classList.add("hidden");
    el("modalTableTitle").textContent = `Desglose por Proyecto (${projects.length})`;
    el("modalTableHead").innerHTML = `
      <tr>
        <th>PROYECTO</th>
        <th class="num">ZONAS</th>
        <th class="num">HP (PROSPECTOS)</th>
        <th class="num">CONDOMINIOS</th>
      </tr>
    `;

    el("modalTableBody").innerHTML = projects
      .map(
        (p) => `
        <tr>
          <td>${escapeHtml(p.name)}</td>
          <td class="num">${p.enriched ? fmtNum(getFilteredRegions(p).length) : "—"}</td>
          <td class="num">${p.hp !== null && p.hp !== undefined ? fmtNum(p.hp) : "—"}</td>
          <td class="num">${p.enriched ? fmtNum(p.condominios) : "—"}</td>
        </tr>
      `
      )
      .join("");

    currentModalExportName = `estado_${stateName.toLowerCase().replace(/[^a-z0-9]+/g, "_")}.csv`;
    currentModalExportRows = [
      ["ESTADO", "PROYECTO", "ZONAS", "HP", "CONDOMINIOS"],
      ...projects.map((p) => [
        stateName,
        p.name,
        p.enriched ? getFilteredRegions(p).length : "",
        p.hp ?? "",
        p.enriched ? p.condominios : ""
      ])
    ];

    el("detailModal").classList.remove("hidden");
  }

  function closeModal() {
    el("detailModal").classList.add("hidden");
  }

  loadReport();
})();
