const storageKey = "evsewa_station_manager_token";
const state = {
  token: null,
  stationId: null,
  ws: null,
  occupancyHistory: [],
  analytics: {
    granularity: "week",
    offset: 0,
    anchorDate: new Date().toISOString().slice(0, 10),
    selectedBucketIndex: null,
  },
  history: {
    status: "all",
    offset: 0,
    limit: 5,
  },
  bucketView: null,
  pauseModalOpen: false,
  actionInFlight: false,
};

const colors = ["#2e7d32", "#66bb6a", "#93c47d", "#b7d7a8", "#c62828"];

const loginShell = document.getElementById("loginShell");
const dashboardShell = document.getElementById("dashboardShell");
const loginForm = document.getElementById("loginForm");
const stationSelect = document.getElementById("stationSelect");
const passwordInput = document.getElementById("passwordInput");
const loginError = document.getElementById("loginError");
const logoutButton = document.getElementById("logoutButton");

const stationName = document.getElementById("stationName");
const stationMeta = document.getElementById("stationMeta");
const lastUpdatedLabel = document.getElementById("lastUpdatedLabel");
const kpiGrid = document.getElementById("kpiGrid");
const revenueTitle = document.getElementById("revenueTitle");
const revenueBars = document.getElementById("revenueBars");
const analyticsRangeLabel = document.getElementById("analyticsRangeLabel");
const analyticsBucketDetail = document.getElementById("analyticsBucketDetail");
const analyticsSummary = document.getElementById("analyticsSummary");
const revenuePrevButton = document.getElementById("revenuePrevButton");
const revenueNextButton = document.getElementById("revenueNextButton");
const analyticsDatePickerWrap = document.getElementById("analyticsDatePickerWrap");
const analyticsDatePicker = document.getElementById("analyticsDatePicker");
const statusDonut = document.getElementById("statusDonut");
const statusLegend = document.getElementById("statusLegend");
const occupancySparkline = document.getElementById("occupancySparkline");
const pulseStats = document.getElementById("pulseStats");
const stationInfo = document.getElementById("stationInfo");
const portsGrid = document.getElementById("portsGrid");
const activeSessionCards = document.getElementById("activeSessionCards");
const activeReservationsTable = document.getElementById("activeReservationsTable");
const queueTable = document.getElementById("queueTable");
const upcomingTable = document.getElementById("upcomingTable");
const recentReservationsTable = document.getElementById("recentReservationsTable");
const historyRangeLabel = document.getElementById("historyRangeLabel");
const historyPrevButton = document.getElementById("historyPrevButton");
const historyNextButton = document.getElementById("historyNextButton");

const currency = new Intl.NumberFormat("en-NP", {
  style: "currency",
  currency: "NPR",
  maximumFractionDigits: 2,
});

const number = new Intl.NumberFormat("en-NP", {
  maximumFractionDigits: 1,
});

function formatMoney(value) {
  return currency.format(Number(value || 0));
}

function formatNumber(value) {
  return number.format(Number(value || 0));
}

function formatDateTime(value) {
  if (!value) return "--";
  return new Date(value).toLocaleString([], {
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
  });
}

function formatTimeOnly(value) {
  if (!value) return "--";
  return new Date(value).toLocaleTimeString([], {
    hour: "numeric",
    minute: "2-digit",
  });
}

function formatDurationMinutes(value) {
  const total = Math.max(0, Math.round(Number(value || 0)));
  const hours = Math.floor(total / 60);
  const minutes = total % 60;
  if (hours && minutes) return `${hours}h ${minutes}m`;
  if (hours) return `${hours}h`;
  return `${minutes}m`;
}

async function fetchJson(url, options = {}, useAuth = true) {
  const headers = { ...(options.headers || {}) };
  if (useAuth && state.token) {
    headers.Authorization = `Bearer ${state.token}`;
  }
  if (options.body) headers["Content-Type"] = "application/json";
  const response = await fetch(url, { ...options, headers });
  if (!response.ok) {
    let message = "Request failed";
    try {
      const payload = await response.json();
      message = payload.detail || payload.message || message;
    } catch (_error) {
      message = response.statusText || message;
    }
    throw new Error(message);
  }
  if (response.status === 204) return null;
  return response.json();
}

function openPauseModal(label, fallbackReason = "") {
  return new Promise((resolve) => {
    const overlay = document.createElement("div");
    overlay.className = "pause-modal-backdrop";
    overlay.innerHTML = `
      <div class="pause-modal" role="dialog" aria-modal="true" aria-label="${label}">
        <div class="pause-modal-head">
          <div>
            <strong>${label}</strong>
            <p>Choose how long this should stay paused.</p>
          </div>
          <button class="ghost-button pause-modal-close" type="button">Cancel</button>
        </div>
        <div class="pause-modal-presets">
          ${[15, 30, 60, 120].map((minutes) => `<button class="pause-preset" data-minutes="${minutes}" type="button">${minutes} min</button>`).join("")}
        </div>
        <label class="pause-modal-field">
          <span>Custom minutes</span>
          <input id="pauseDurationInput" type="number" min="1" max="1440" value="30" />
        </label>
        <label class="pause-modal-field">
          <span>Reason</span>
          <input id="pauseReasonInput" type="text" maxlength="120" value="${fallbackReason}" />
        </label>
        <div class="pause-modal-actions">
          <button class="ghost-button pause-modal-cancel" type="button">Close</button>
          <button class="pause-modal-submit" type="button">Apply pause</button>
        </div>
      </div>
    `;

    state.pauseModalOpen = true;
    const cleanup = (value) => {
      state.pauseModalOpen = false;
      overlay.remove();
      resolve(value);
    };

    const durationInput = overlay.querySelector("#pauseDurationInput");
    const reasonInput = overlay.querySelector("#pauseReasonInput");
    const submit = () => {
      const duration = Number(durationInput.value);
      if (!Number.isFinite(duration) || duration < 1 || duration > 1440) {
        window.alert("Enter a valid duration between 1 and 1440 minutes.");
        return;
      }
      cleanup({
        duration_minutes: Math.round(duration),
        reason: (reasonInput.value || "").trim(),
      });
    };

    overlay.addEventListener("click", (event) => {
      if (event.target === overlay) cleanup(null);
    });
    overlay.querySelector(".pause-modal-close").addEventListener("click", () => cleanup(null));
    overlay.querySelector(".pause-modal-cancel").addEventListener("click", () => cleanup(null));
    overlay.querySelector(".pause-modal-submit").addEventListener("click", submit);
    overlay.querySelectorAll(".pause-preset").forEach((button) => {
      button.addEventListener("click", () => {
        durationInput.value = button.dataset.minutes;
      });
    });

    document.body.appendChild(overlay);
    durationInput.focus();
    durationInput.select();
  });
}

async function refreshDashboardViews() {
  const [dashboard] = await Promise.all([fetchJson("/admin/dashboard"), loadAnalytics(), loadHistory()]);
  renderDashboard(dashboard);
}

async function runDashboardAction(action) {
  state.actionInFlight = true;
  try {
    await action();
    await refreshDashboardViews();
  } finally {
    state.actionInFlight = false;
  }
}

async function loadStations() {
  const stations = await fetchJson("/admin/stations", {}, false);
  stationSelect.innerHTML = '<option value="">Select a station</option>';
  for (const station of stations) {
    const option = document.createElement("option");
    option.value = station.id;
    option.textContent = `${station.name} · ${station.city}`;
    stationSelect.appendChild(option);
  }
}

function setLoggedOut() {
  if (state.ws) {
    state.ws.close();
    state.ws = null;
  }
  state.token = null;
  state.stationId = null;
  state.occupancyHistory = [];
  localStorage.removeItem(storageKey);
  dashboardShell.classList.add("hidden");
  loginShell.classList.remove("hidden");
}

function setActiveButton(groupId, attr, value) {
  const group = document.getElementById(groupId);
  if (!group) return;
  for (const button of group.querySelectorAll("button")) {
    button.classList.toggle("active", button.dataset[attr] === value);
  }
}

function renderKpis(metrics) {
  const cards = [
    ["Active sessions", metrics.active_sessions, null],
    ["Queued sessions", metrics.queued_sessions, null],
    ["Available ports", metrics.available_ports, null],
    ["Revenue today", formatMoney(metrics.revenue_today), "day"],
    ["Month revenue", formatMoney(metrics.revenue_this_month), "month"],
    ["Energy today", `${formatNumber(metrics.energy_today_kwh)} kWh`, null],
  ];
  kpiGrid.innerHTML = cards
    .map(
      ([label, value, revenueTarget]) => `
        <article class="kpi-card" ${revenueTarget ? `data-revenue-target="${revenueTarget}"` : ""}>
          <span>${label}</span>
          <strong>${value}</strong>
        </article>
      `,
    )
    .join("");

  kpiGrid.querySelectorAll("[data-revenue-target]").forEach((card) => {
    card.style.cursor = "pointer";
    card.addEventListener("click", () => {
      state.analytics.granularity = card.dataset.revenueTarget;
      state.analytics.offset = 0;
      state.analytics.selectedBucketIndex = null;
      if (state.analytics.granularity === "day") {
        state.analytics.anchorDate = new Date().toISOString().slice(0, 10);
      }
      loadAnalytics();
    });
  });
}

function renderRevenueBars(points, granularity) {
  if (granularity === "day") {
    const maxRevenue = Math.max(...points.map((point) => point.revenue), 1);
    revenueBars.className = "compact-bar-chart";
    revenueBars.innerHTML = points
      .map((point, index) => {
        const height = Math.max((point.revenue / maxRevenue) * 100, point.revenue > 0 ? 10 : 4);
        return `
          <button class="mini-bar-col revenue-bar-button ${state.analytics.selectedBucketIndex === index ? "selected" : ""}" data-bucket-index="${index}" type="button" title="${point.label} · ${formatMoney(point.revenue)}">
            <div class="mini-bar-track">
              <div class="mini-bar-fill" style="height:${height}%"></div>
            </div>
            <span class="mini-bar-label">${point.label.slice(0, 2)}</span>
          </button>
        `;
      })
      .join("");
  } else {
    const maxRevenue = Math.max(...points.map((point) => point.revenue), 1);
    const width = 680;
    const height = 220;
    const leftPad = 24;
    const bottomPad = 28;
    const usableWidth = width - leftPad * 2;
    const usableHeight = height - 52;
    const step = points.length > 1 ? usableWidth / (points.length - 1) : usableWidth;
    const coords = points.map((point, index) => {
      const x = leftPad + index * step;
      const y = 18 + usableHeight - (point.revenue / maxRevenue) * usableHeight;
      return { ...point, x, y: Number.isFinite(y) ? y : 18 + usableHeight };
    });
    const linePath = coords
      .map((point, index) => `${index === 0 ? "M" : "L"} ${point.x} ${point.y}`)
      .join(" ");
    const areaPath = `${linePath} L ${coords.at(-1)?.x ?? leftPad} ${18 + usableHeight} L ${coords[0]?.x ?? leftPad} ${18 + usableHeight} Z`;

    revenueBars.className = "line-chart-wrap";
    revenueBars.innerHTML = `
      <svg class="line-chart" viewBox="0 0 ${width} ${height}" preserveAspectRatio="none">
        <path class="line-area" d="${areaPath}"></path>
        <path class="line-stroke" d="${linePath}"></path>
        ${coords
          .map(
            (point, index) => `
              <g class="line-point-group">
                <circle class="line-point-hit revenue-line-hit ${state.analytics.selectedBucketIndex === index ? "selected" : ""}" data-bucket-index="${index}" cx="${point.x}" cy="${point.y}" r="16"></circle>
                <circle class="line-point ${state.analytics.selectedBucketIndex === index ? "selected" : ""}" cx="${point.x}" cy="${point.y}" r="5"></circle>
                ${
                  granularity === "month" && index % 2 === 1
                    ? ""
                    : `<text class="line-label" x="${point.x}" y="${height - 8}" text-anchor="middle">${point.label}</text>`
                }
              </g>
            `,
          )
          .join("")}
      </svg>
    `;
  }

  revenueBars.querySelectorAll(".revenue-bar-button, .revenue-line-hit").forEach((button) => {
    button.addEventListener("click", () => {
      loadBucketHistory(Number(button.dataset.bucketIndex));
    });
  });
}

function renderSelectedBucketDetail(points) {
  const index = state.analytics.selectedBucketIndex;
  if (index == null || !points[index]) {
    analyticsBucketDetail.classList.add("hidden");
    analyticsBucketDetail.innerHTML = "";
    return;
  }
  const point = points[index];
  analyticsBucketDetail.classList.remove("hidden");
  analyticsBucketDetail.innerHTML = `
    <div class="metric-pill">
      <span>Selected</span>
      <strong>${point.label}</strong>
    </div>
    <div class="metric-pill">
      <span>Revenue</span>
      <strong>${formatMoney(point.revenue)}</strong>
    </div>
    <div class="metric-pill">
      <span>Sessions</span>
      <strong>${point.sessions}</strong>
    </div>
    <div class="metric-pill">
      <span>Energy</span>
      <strong>${formatNumber(point.energy_kwh)} kWh</strong>
    </div>
  `;
}

function renderAnalytics(payload) {
  const titles = {
    day: "Daily revenue",
    week: "Weekly revenue",
    month: "Monthly revenue",
  };
  revenueTitle.textContent = titles[payload.granularity] || "Revenue";
  analyticsRangeLabel.textContent = payload.period_label;
  revenueNextButton.disabled = payload.offset === 0;
  analyticsDatePickerWrap.classList.toggle("hidden", payload.granularity !== "day");
  analyticsDatePicker.value = state.analytics.anchorDate;
  renderRevenueBars(payload.points, payload.granularity);
  analyticsSummary.innerHTML = `
    <div class="metric-pill">
      <span>Revenue</span>
      <strong>${formatMoney(payload.summary.revenue)}</strong>
    </div>
    <div class="metric-pill">
      <span>Sessions</span>
      <strong>${payload.summary.sessions}</strong>
    </div>
    <div class="metric-pill">
      <span>Energy</span>
      <strong>${formatNumber(payload.summary.energy_kwh)} kWh</strong>
    </div>
    <div class="metric-pill">
      <span>Avg ticket</span>
      <strong>${formatMoney(payload.summary.average_session_value)}</strong>
    </div>
  `;
  setActiveButton("revenueGranularity", "granularity", payload.granularity);
  renderSelectedBucketDetail(payload.points);
}

function renderStatus(statusBreakdown) {
  const total = statusBreakdown.reduce((sum, item) => sum + item.count, 0);
  let cursor = 0;
  const segments = statusBreakdown
    .map((item, index) => {
      const angle = total ? (item.count / total) * 360 : 0;
      const start = cursor;
      const end = cursor + angle;
      cursor = end;
      return `${colors[index % colors.length]} ${start}deg ${end}deg`;
    })
    .join(", ");

  statusDonut.style.background = total
    ? `conic-gradient(${segments})`
    : "conic-gradient(#2f3c46 0deg 360deg)";
  statusDonut.dataset.total = `${total}\nTotal`;
  statusLegend.innerHTML = statusBreakdown
    .map(
      (item, index) => `
        <div class="legend-item">
          <span class="legend-label">
            <span class="swatch" style="background:${colors[index % colors.length]}"></span>
            ${item.label}
          </span>
          <strong class="legend-count">${item.count}</strong>
        </div>
      `,
    )
    .join("");
}

function renderSparkline(metrics) {
  state.occupancyHistory.push(metrics.occupancy_percent);
  if (state.occupancyHistory.length > 20) state.occupancyHistory.shift();
  const points = state.occupancyHistory;
  if (!points.length) {
    occupancySparkline.innerHTML = "";
    return;
  }
  const step = points.length > 1 ? 320 / (points.length - 1) : 320;
  const plot = points
    .map((value, index) => {
      const x = index * step;
      const y = 110 - (Math.max(0, Math.min(100, value)) / 100) * 90;
      return `${x},${y}`;
    })
    .join(" ");

  occupancySparkline.innerHTML = `
    <polyline fill="rgba(31,210,170,0.12)" stroke="none" points="0,110 ${plot} 320,110"></polyline>
    <polyline fill="none" stroke="#2e7d32" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" points="${plot}"></polyline>
  `;

  const pressureLabel =
    metrics.projected_queue_next_hour > 0 || metrics.queue_size > 0
      ? "High pressure"
      : metrics.occupancy_percent >= 75
        ? "Rising load"
        : "Stable flow";
  const packedText =
    metrics.minutes_until_packed == null
      ? "No full-load risk"
      : `Packed in ${formatDurationMinutes(metrics.minutes_until_packed)}`;

  pulseStats.innerHTML = `
    <div class="metric-pill"><span>Occupancy</span><strong>${formatNumber(metrics.occupancy_percent)}%</strong></div>
    <div class="metric-pill"><span>Live queue</span><strong>${formatNumber(metrics.queue_size)}</strong></div>
    <div class="metric-pill"><span>Projected queue</span><strong>${formatNumber(metrics.projected_queue_next_hour)}</strong></div>
    <div class="metric-pill"><span>Wait time</span><strong>${formatNumber(metrics.estimated_wait_minutes)} min</strong></div>
    <div class="metric-pill"><span>Next slot</span><strong>${formatNumber(metrics.next_slot_free_in_minutes)} min</strong></div>
    <div class="metric-pill"><span>Pressure</span><strong>${pressureLabel}</strong></div>
    <div class="metric-pill"><span>Capacity outlook</span><strong>${packedText}</strong></div>
  `;
}

function renderStationInfo(payload) {
  const { station, metrics } = payload;
  const activeControls = payload.active_controls || [];
  const pauseSummary = payload.station_paused
    ? `Paused until ${formatDateTime(payload.station_paused_until)}${payload.station_pause_reason ? ` - ${payload.station_pause_reason}` : ""}`
    : "Running normally";
  const controlsMarkup = activeControls.length
    ? activeControls
        .map(
          (control) => `
            <div class="control-row">
              <span>
                <strong>${control.port_number ? `Port ${control.port_number}` : "Station"}</strong>
                paused until ${formatDateTime(control.ends_at)}${control.reason ? ` - ${control.reason}` : ""}
              </span>
              <button class="ghost-button control-clear-button" data-control-id="${control.id}" type="button">Resume</button>
            </div>
          `,
        )
        .join("")
    : "No active overrides";

  stationInfo.innerHTML = `
    <div><dt>Location</dt><dd>${station.location}</dd></div>
    <div><dt>Connectors</dt><dd>${station.slot_types.join(", ") || "--"}</dd></div>
    <div><dt>Chargers</dt><dd>${station.num_chargers}</dd></div>
    <div><dt>Avg power</dt><dd>${formatNumber(station.avg_power_kw)} kW</dd></div>
    <div><dt>Reviews</dt><dd>${metrics.avg_rating ?? "--"} (${metrics.review_count})</dd></div>
    <div><dt>Total revenue</dt><dd>${formatMoney(metrics.total_revenue)}</dd></div>
    <div><dt>Station pause</dt><dd>${pauseSummary}</dd></div>
    <div><dt>Manager action</dt><dd>
      <button class="ghost-button" id="pauseStationButton" type="button">Pause station</button>
    </dd></div>
    <div style="grid-column: 1 / -1;"><dt>Active controls</dt><dd>${controlsMarkup}</dd></div>
  `;

  const pauseButton = document.getElementById("pauseStationButton");
  if (pauseButton) {
    pauseButton.onclick = async () => {
      const payload = await openPauseModal("Pause station", "Temporary station pause");
      if (!payload) return;
      await runDashboardAction(() =>
        fetchJson("/admin/controls/station/pause", { method: "POST", body: JSON.stringify(payload) })
      );
    };
  }

  stationInfo.querySelectorAll(".control-clear-button").forEach((button) => {
    button.addEventListener("click", async () => {
      await runDashboardAction(() =>
        fetchJson(`/admin/controls/${button.dataset.controlId}`, { method: "DELETE" })
      );
    });
  });
}

function renderPorts(ports) {
  portsGrid.innerHTML = ports
    .map((port) => {
      const isPaused = Boolean(port.paused);
      const isAvailable = !isPaused && Boolean(port.available);
      const badgeClass = isPaused ? "status-live" : isAvailable ? "status-open" : "status-live";
      const badgeLabel = isPaused ? "Paused" : isAvailable ? "Available" : "Charging";
      const summaryText = isPaused
        ? `Paused until ${formatDateTime(port.paused_until)}${port.pause_reason ? ` - ${port.pause_reason}` : ""}`
        : `Busy until: ${formatDateTime(port.active_until)}`;
      return `
        <article class="port-card ${isPaused ? "port-card-paused" : ""}">
          <header>
            <div>
              <strong>${port.label}</strong>
              <div>${port.type} - ${port.plug} - ${port.power}</div>
            </div>
            <span class="status-badge ${badgeClass}">${badgeLabel}</span>
          </header>
          <div class="port-meta">
            <span>Reservation: ${port.active_reservation_id ?? "--"}</span>
            <span>${summaryText}</span>
            <span>Charge: ${port.active_charge_percent ?? "--"}%</span>
          </div>
          <div style="margin-top: 12px; display: flex; gap: 8px; flex-wrap: wrap;">
            ${isPaused ? `<button class="ghost-button control-clear-button" data-port-number="${port.port_number}" type="button">Resume port</button>` : `<button class="ghost-button pause-port-button" data-port-number="${port.port_number}" type="button">Pause port</button>`}
          </div>
        </article>
      `;
    })
    .join("");

  portsGrid.querySelectorAll(".pause-port-button").forEach((button) => {
    button.addEventListener("click", async () => {
      const payload = await openPauseModal(`Pause Port ${button.dataset.portNumber}`, "Temporary port pause");
      if (!payload) return;
      await runDashboardAction(() =>
        fetchJson(`/admin/controls/port/${button.dataset.portNumber}/pause`, {
          method: "POST",
          body: JSON.stringify(payload),
        })
      );
    });
  });

  portsGrid.querySelectorAll(".control-clear-button").forEach((button) => {
    button.addEventListener("click", async () => {
      const portNumber = Number(button.dataset.portNumber);
      const dashboard = await fetchJson("/admin/dashboard");
      const controls = dashboard.active_controls || [];
      const match = controls.find((control) => control.port_number === portNumber);
      if (!match) {
        window.alert("No active pause found for this port.");
        return;
      }
      await runDashboardAction(() =>
        fetchJson(`/admin/controls/${match.id}`, { method: "DELETE" })
      );
    });
  });
}

function renderActiveSessionCards(items) {
  if (!items.length) {
    activeSessionCards.innerHTML = `
      <article class="active-session-empty">
        <strong>No live charging sessions</strong>
        <span>The station is ready for the next vehicle.</span>
      </article>
    `;
    return;
  }

  activeSessionCards.innerHTML = items
    .map((item) => {
      const current = Math.max(0, Math.min(100, Number(item.current_percent ?? 0)));
      const target = Math.max(current, Math.min(100, Number(item.target_percent ?? current)));
      const start = new Date(item.start_time);
      const end = new Date(item.end_time);
      const durationMinutes = Math.max((end - start) / 60000, 1);
      const remainingMinutes = Math.max((end - new Date()) / 60000, 0);
      return `
        <article class="active-session-card">
          <header>
            <div>
              <span class="active-session-port">Port ${item.port_number ?? "--"}</span>
              <h3>${item.user_name || `User #${item.user_id}`}</h3>
            </div>
            <span class="status-badge status-live">Charging</span>
          </header>
          <div class="active-session-progress">
            <div class="active-session-progress-top">
              <strong>${current}%</strong>
              <span>Target ${target}%</span>
            </div>
            <div class="active-session-track">
              <span class="active-session-fill" style="width:${current}%"></span>
              <span class="active-session-target" style="left:${target}%"></span>
            </div>
          </div>
          <div class="active-session-meta">
            <div><span>Started</span><strong>${formatTimeOnly(item.start_time)}</strong></div>
            <div><span>Ends</span><strong>${formatTimeOnly(item.end_time)}</strong></div>
            <div><span>Remaining</span><strong>${formatDurationMinutes(remainingMinutes)}</strong></div>
            <div><span>Revenue</span><strong>${formatMoney(item.estimated_price)}</strong></div>
          </div>
          <div class="active-session-foot">
            <span>${formatDurationMinutes(durationMinutes)} session window</span>
            <span>${String(item.status || "active").replace(/_/g, " ")}</span>
          </div>
        </article>
      `;
    })
    .join("");
}

function renderTableRows(target, items, type) {
  if (!items.length) {
    target.innerHTML = '<tr><td class="empty-cell" colspan="6">No records available.</td></tr>';
    return;
  }
  if (type === "active") {
    target.innerHTML = items
      .map(
        (item) => `
          <tr>
            <td>${item.user_name || `User #${item.user_id}`}</td>
            <td>${item.port_number ?? "--"}</td>
            <td><span class="table-status">${item.status}</span></td>
            <td>${item.current_percent ?? "--"}% -> ${item.target_percent ?? "--"}%</td>
            <td>${formatTimeOnly(item.start_time)} - ${formatTimeOnly(item.end_time)}</td>
            <td>${formatMoney(item.estimated_price)}</td>
          </tr>
        `,
      )
      .join("");
    return;
  }
  if (type === "queue" || type === "upcoming") {
    target.innerHTML = items
      .map(
        (item) => `
          <tr>
            <td>${item.user_name || `User #${item.user_id}`}</td>
            <td>${item.port_number ?? "--"}</td>
            <td>
              <div>${formatTimeOnly(item.start_time)}</div>
              <div style="margin-top:8px;">
                <button class="ghost-button start-now-button" data-reservation-id="${item.id}" type="button">Start now</button>
              </div>
            </td>
          </tr>
        `,
      )
      .join("");
    target.querySelectorAll('.start-now-button').forEach((button) => {
      button.addEventListener('click', async () => {
        try {
          await runDashboardAction(() =>
            fetchJson(`/admin/reservations/${button.dataset.reservationId}/start-now`, { method: 'PATCH' })
          );
        } catch (error) {
          window.alert(error.message || 'Unable to start reservation now.');
        }
      });
    });
    return;
  }
  target.innerHTML = items
    .map(
      (item) => `
        <tr>
          <td>${item.user_name || `User #${item.user_id}`}</td>
          <td><span class="table-status">${String(item.status || "").replace(/_/g, " ")}</span></td>
          <td>${item.port_number ?? "--"}</td>
          <td>${formatDateTime(item.start_time)}</td>
          <td>${formatNumber(item.requested_kwh)} kWh</td>
          <td>${formatMoney(item.estimated_price)}</td>
        </tr>
      `,
    )
    .join("");
}

function renderDashboard(payload) {
  const { station, metrics } = payload;
  stationName.textContent = station.name;
  stationMeta.textContent = `${station.city} · ${station.address} · ${station.telephone || "No phone listed"}`;
  lastUpdatedLabel.textContent = `Live as of ${new Date(payload.generated_at).toLocaleTimeString([], {
    hour: "numeric",
    minute: "2-digit",
    second: "2-digit",
  })}`;
  renderKpis(metrics);
  renderStatus(payload.status_breakdown);
  renderSparkline(metrics);
  renderStationInfo(payload);
  renderPorts(payload.ports);
  renderActiveSessionCards(payload.active_reservations);
  renderTableRows(activeReservationsTable, payload.active_reservations, "active");
  renderTableRows(queueTable, payload.queued_reservations, "queue");
  renderTableRows(upcomingTable, payload.upcoming_reservations, "upcoming");
}

function renderHistory(payload) {
  if (state.bucketView) {
    historyRangeLabel.textContent = payload.total
      ? `${state.bucketView.label} · ${payload.total} record${payload.total === 1 ? "" : "s"}`
      : `${state.bucketView.label} · No records`;
    historyPrevButton.disabled = true;
    historyNextButton.disabled = true;
  } else {
    const start = payload.total === 0 ? 0 : payload.offset + 1;
    const end = Math.min(payload.offset + payload.limit, payload.total);
    historyRangeLabel.textContent = payload.total ? `Records ${start}-${end} of ${payload.total}` : "No records";
    historyPrevButton.disabled = payload.offset === 0;
    historyNextButton.disabled = payload.offset + payload.limit >= payload.total;
  }
  renderTableRows(recentReservationsTable, payload.items, "recent");
  setActiveButton("historyStatusFilter", "status", payload.status);
}

function renderBucketHistory(payload) {
  historyRangeLabel.textContent = payload.total
    ? `${payload.bucket_label} · ${payload.total} record${payload.total === 1 ? "" : "s"}`
    : `${payload.bucket_label} · No records`;
  historyPrevButton.disabled = true;
  historyNextButton.disabled = true;
  renderTableRows(recentReservationsTable, payload.items, "recent");
}

async function loadAnalytics() {
  const params = new URLSearchParams({
    granularity: state.analytics.granularity,
    offset: String(state.analytics.offset),
  });
  if (state.analytics.granularity === "day" && state.analytics.anchorDate) {
    params.set("anchor_date", state.analytics.anchorDate);
  }
  const payload = await fetchJson(`/admin/analytics?${params.toString()}`);
  if (
    state.analytics.selectedBucketIndex != null &&
    state.analytics.selectedBucketIndex >= payload.points.length
  ) {
    state.analytics.selectedBucketIndex = null;
  }
  renderAnalytics(payload);
}

async function loadHistory() {
  state.bucketView = null;
  const params = new URLSearchParams({
    status: state.history.status,
    limit: String(state.history.limit),
    offset: String(state.history.offset),
  });
  const payload = await fetchJson(`/admin/history?${params.toString()}`);
  renderHistory(payload);
}

async function loadBucketHistory(bucketIndex) {
  state.analytics.selectedBucketIndex = bucketIndex;
  state.bucketView = { bucketIndex, label: "Selected revenue bucket" };
  const params = new URLSearchParams({
    granularity: state.analytics.granularity,
    offset: String(state.analytics.offset),
    bucket_index: String(bucketIndex),
  });
  if (state.analytics.granularity === "day" && state.analytics.anchorDate) {
    params.set("anchor_date", state.analytics.anchorDate);
  }
  const payload = await fetchJson(`/admin/history/bucket?${params.toString()}`);
  state.bucketView.label = payload.bucket_label;
  await loadAnalytics();
  renderBucketHistory(payload);
}

function connectWebSocket() {
  if (state.ws) state.ws.close();
  const protocol = window.location.protocol === "https:" ? "wss" : "ws";
  state.ws = new WebSocket(`${protocol}://${window.location.host}/admin/ws/station?token=${encodeURIComponent(state.token)}`);
  state.ws.onmessage = (event) => {
    if (state.pauseModalOpen || state.actionInFlight) return;
    const message = JSON.parse(event.data);
    if (message.type === "station_manager_dashboard") renderDashboard(message.payload);
  };
  state.ws.onclose = () => {
    setTimeout(() => {
      if (state.token) connectWebSocket();
    }, 2000);
  };
}

async function bootstrapDashboard() {
  const payload = await fetchJson("/admin/dashboard");
  loginShell.classList.add("hidden");
  dashboardShell.classList.remove("hidden");
  renderDashboard(payload);
  await Promise.all([loadAnalytics(), loadHistory()]);
  connectWebSocket();
}

loginForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  loginError.textContent = "";
  try {
    const payload = await fetchJson(
      "/admin/login",
      {
        method: "POST",
        body: JSON.stringify({
          station_id: Number(stationSelect.value),
          password: passwordInput.value,
        }),
      },
      false,
    );
    state.token = payload.access_token;
    state.stationId = payload.station_id;
    localStorage.setItem(storageKey, payload.access_token);
    await bootstrapDashboard();
  } catch (error) {
    loginError.textContent = error.message;
  }
});

logoutButton.addEventListener("click", () => setLoggedOut());

document.getElementById("revenueGranularity")?.addEventListener("click", (event) => {
  const button = event.target.closest("button[data-granularity]");
  if (!button) return;
  state.analytics.granularity = button.dataset.granularity;
  state.analytics.offset = 0;
  if (state.analytics.granularity === "day") {
    state.analytics.anchorDate = analyticsDatePicker.value || new Date().toISOString().slice(0, 10);
  }
  loadAnalytics();
});

analyticsDatePicker?.addEventListener("change", () => {
  state.analytics.anchorDate = analyticsDatePicker.value;
  state.analytics.offset = 0;
  state.analytics.granularity = "day";
  state.analytics.selectedBucketIndex = null;
  loadAnalytics();
});

revenuePrevButton?.addEventListener("click", () => {
  state.analytics.offset += 1;
  state.analytics.selectedBucketIndex = null;
  loadAnalytics();
});

revenueNextButton?.addEventListener("click", () => {
  if (state.analytics.offset === 0) return;
  state.analytics.offset -= 1;
  state.analytics.selectedBucketIndex = null;
  loadAnalytics();
});

document.getElementById("historyStatusFilter")?.addEventListener("click", (event) => {
  const button = event.target.closest("button[data-status]");
  if (!button) return;
  state.history.status = button.dataset.status;
  state.history.offset = 0;
  loadHistory();
});

historyPrevButton?.addEventListener("click", () => {
  state.history.offset = Math.max(0, state.history.offset - state.history.limit);
  loadHistory();
});

historyNextButton?.addEventListener("click", () => {
  state.history.offset += state.history.limit;
  loadHistory();
});

async function boot() {
  await loadStations();
  analyticsDatePicker.value = state.analytics.anchorDate;
  const savedToken = localStorage.getItem(storageKey);
  if (!savedToken) return;
  state.token = savedToken;
  try {
    await fetchJson("/admin/me");
    await bootstrapDashboard();
  } catch (_error) {
    setLoggedOut();
  }
}

boot().catch((error) => {
  loginError.textContent = error.message;
});
