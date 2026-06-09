/**
 * OpenVPN WebUI - Vue 3 Frontend Application
 */

const { createApp, ref, computed, onMounted, nextTick, watch } = Vue;

function getToken() {
  return localStorage.getItem("ovpn_token") || "";
}

async function api(path, opts = {}) {
  const headers = {
    "Content-Type": "application/json",
    "Authorization": `Bearer ${getToken()}`,
    ...opts.headers,
  };
  const res = await fetch(path, { ...opts, headers });
  if (res.status === 401) {
    localStorage.removeItem("ovpn_token");
    window.location.href = "/login.html";
    throw new Error("Unauthorized");
  }
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const ct = res.headers.get("Content-Type") || "";
  if (ct.includes("application/json")) return res.json();
  return res.text();
}

function logout() {
  fetch("/api/logout", {
    method: "POST",
    headers: { "Content-Type": "application/json", "Authorization": `Bearer ${getToken()}` },
  }).catch(() => {});
  localStorage.removeItem("ovpn_token");
  window.location.href = "/login.html";
}

const app = createApp({
  setup() {
    const activeTab = ref("dashboard");
    const serverRunning = ref(false);
    const loading = ref(false);
    const msg = ref("");
    const msgType = ref("ok");
    const pageLoading = ref(true);

    const statusData = ref({ total_connected: 0, uptime: "", connected_clients: [] });
    const clients = ref([]);
    const logs = ref([]);
    const configText = ref("");
    const newClientName = ref("");

    const tabs = [
      { id: "dashboard", label: "仪表盘", icon: "layout-dashboard" },
      { id: "clients", label: "客户端", icon: "users" },
      { id: "logs", label: "日志", icon: "scroll-text" },
      { id: "config", label: "配置", icon: "settings" },
    ];

    const connectedClients = computed(() => statusData.value.connected_clients || []);
    const totalBytesIn = computed(() => connectedClients.value.reduce((s, c) => s + (c.bytes_in || 0), 0));
    const totalBytesOut = computed(() => connectedClients.value.reduce((s, c) => s + (c.bytes_out || 0), 0));

    function clearMsg() { msg.value = ""; }
    function flash(text, type = "ok") {
      msg.value = text; msgType.value = type;
      setTimeout(clearMsg, 5000);
    }
    function formatBytes(bytes) {
      if (!bytes || bytes === 0) return "0 B";
      const k = 1024, sizes = ["B", "KB", "MB", "GB", "TB"];
      const i = Math.floor(Math.log(bytes) / Math.log(k));
      return parseFloat((bytes / Math.pow(k, i)).toFixed(1)) + " " + sizes[i];
    }

    async function fetchStatus() {
      try { const d = await api("/api/server/status"); serverRunning.value = d.running; statusData.value = d; } catch (e) {}
    }
    async function fetchClients() {
      try { const d = await api("/api/clients"); clients.value = d.clients || []; } catch (e) {}
    }
    async function fetchLogs() {
      try { const d = await api("/api/server/logs?lines=100"); logs.value = d.logs || []; } catch (e) {}
    }
    async function fetchConfig() {
      try { const d = await api("/api/server/config"); configText.value = d.config || ""; } catch (e) {}
    }

    async function serverAction(action) {
      loading.value = true;
      try {
        const d = await api(`/api/server/${action}`, { method: "POST" });
        flash(d.message || `${action} done`, d.success ? "ok" : "err");
        setTimeout(fetchStatus, 800);
      } catch (e) { flash(`操作失败`, "err"); }
      finally { loading.value = false; }
    }

    async function createClient() {
      const name = newClientName.value.trim();
      if (!name) { flash("请输入客户端名称", "err"); return; }
      loading.value = true;
      try {
        const d = await api("/api/clients", { method: "POST", body: JSON.stringify({ name }) });
        flash(d.message, d.success ? "ok" : "err");
        if (d.success) { newClientName.value = ""; await fetchClients(); }
      } catch (e) { flash("创建失败", "err"); }
      finally { loading.value = false; }
    }

    async function revokeClient(name) {
      if (!confirm(`确定要吊销客户端 "${name}" 吗？此操作不可撤销。`)) return;
      loading.value = true;
      try {
        const d = await api(`/api/clients/${encodeURIComponent(name)}`, { method: "DELETE" });
        flash(d.message, d.success ? "ok" : "err");
        if (d.success) await fetchClients();
      } catch (e) { flash("吊销失败", "err"); }
      finally { loading.value = false; }
    }

    function downloadClient(name) {
      window.open(`/api/clients/${encodeURIComponent(name)}/download?token=${getToken()}`, "_blank");
    }

    // ── Init ──
    onMounted(async () => {
      const token = getToken();
      if (!token) { window.location.href = "/login.html"; return; }

      // Verify auth (with retry)
      let authed = false;
      for (let i = 0; i < 3; i++) {
        try {
          const res = await fetch("/api/auth-check", {
            headers: { "Authorization": `Bearer ${token}` },
          });
          if (res.status === 200) { authed = true; break; }
        } catch (e) { /* retry */ }
        await new Promise(r => setTimeout(r, 500));
      }
      if (!authed) { window.location.href = "/login.html"; return; }

      // Load data (don't block rendering)
      pageLoading.value = false;
      fetchStatus();
      fetchClients();
      await nextTick();
      lucide.createIcons();
    });

    watch([activeTab, statusData, clients], async () => { await nextTick(); lucide.createIcons(); });
    watch(activeTab, (tab) => { if (tab === "logs") fetchLogs(); if (tab === "config") fetchConfig(); });

    let timer = null;
    watch(activeTab, (tab) => {
      clearInterval(timer);
      if (tab === "dashboard") timer = setInterval(() => { fetchStatus(); fetchClients(); }, 15000);
    });

    return {
      activeTab, tabs, pageLoading,
      serverRunning, loading, msg, msgType,
      statusData, clients, logs, configText, newClientName,
      connectedClients, totalBytesIn, totalBytesOut,
      fetchStatus, fetchClients, fetchLogs, fetchConfig,
      serverAction, createClient, revokeClient, downloadClient,
      formatBytes, logout,
    };
  },
});

app.mount("#app");
