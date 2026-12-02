import { useEffect, useMemo, useState, type FormEvent } from "react";
import {
  Activity, ArrowRight, Award, Check, CheckCircle2, ChevronRight, Clock3,
  Compass, Cpu, Download, Flag, KeyRound, LockKeyhole, LogIn, MapPin,
  RefreshCw, ShieldCheck, Sparkles, Trophy, Upload, Users, WifiOff, X,
} from "lucide-react";
import { isSupabaseConfigured, supabase } from "./lib/supabase";

type View = "home" | "leaderboard" | "admin";
type TeamState = {
  team_id?: string;
  team_name?: string;
  participant_1_name?: string;
  participant_2_name?: string;
  is_started?: boolean;
  is_completed?: boolean;
  current_level?: number;
  total_levels?: number;
  location_name?: string | null;
  clue_text?: string;
  level_started_at?: string | null;
  started_at?: string | null;
  completed_at?: string | null;
  elapsed_seconds?: number | null;
  game_enabled?: boolean;
  message?: string;
};
type Leader = {
  rank?: number;
  team_id?: string;
  team_name: string;
  total_seconds: number;
  completed_at?: string;
};
type TeamRow = {
  id: string;
  registration_id?: string;
  team_name: string;
  participant_1_name?: string;
  participant_2_name?: string;
  participant_1_registration_id?: string;
  participant_2_registration_id?: string;
  status?: string;
  current_level?: number;
  total_levels?: number;
  total_seconds?: number;
  levels?: Array<{ level_number: number; location_name: string; duration_seconds?: number | null; completed_at?: string | null }>;
};
type Checkpoint = { id?: string; location_name: string; clue_text: string; is_start?: boolean; is_active?: boolean };
type RouteCodeRow = {
  id: string;
  location_name: string;
  clue_text: string;
  physical_code: string;
  team_count: number;
};
type StudentRow = {
  registration_id: string;
  full_name: string;
  mobile: string;
  department?: string;
  year?: string;
  team_id?: string | null;
  team_position?: number | null;
  team_name?: string | null;
};

function prettyTime(seconds?: number | null) {
  if (seconds == null || !Number.isFinite(seconds)) return "—";
  const s = Math.max(0, Math.floor(seconds));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = s % 60;
  return h > 0
    ? `${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}:${String(sec).padStart(2, "0")}`
    : `${String(m).padStart(2, "0")}:${String(sec).padStart(2, "0")}`;
}

function downloadCSV(rows: Array<Record<string, unknown>>, filename: string) {
  if (!rows.length) return;
  const headers = Object.keys(rows[0]);
  const quote = (value: unknown) => {
    const s = String(value ?? "");
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  const csv = [headers.map(quote).join(","), ...rows.map((r) => headers.map((h) => quote(r[h])).join(","))].join("\n");
  const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  a.click();
  URL.revokeObjectURL(url);
}

function parseCSV(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = "";
  let quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const char = text[i];
    if (char === '"' && quoted && text[i + 1] === '"') { cell += '"'; i += 1; }
    else if (char === '"') quoted = !quoted;
    else if (char === "," && !quoted) { row.push(cell.trim()); cell = ""; }
    else if ((char === "\n" || char === "\r") && !quoted) {
      if (char === "\r" && text[i + 1] === "\n") i += 1;
      row.push(cell.trim());
      if (row.some(Boolean)) rows.push(row);
      row = []; cell = "";
    } else cell += char;
  }
  row.push(cell.trim());
  if (row.some(Boolean)) rows.push(row);
  return rows;
}

function readErrorMessage(error: unknown): string {
  if (error instanceof Error) return error.message;
  if (error && typeof error === "object" && "message" in error) {
    const message = (error as { message?: unknown }).message;
    if (typeof message === "string" && message.trim()) return message;
  }
  return "An unexpected error occurred.";
}

function describeAdminAccessError(error: unknown): string {
  const message = readErrorMessage(error);
  const lower = message.toLowerCase();
  if (lower.includes("administrator access required") || lower.includes("admin_users")) {
    return "Your Supabase login is valid, but this account is not promoted as an administrator yet. Run the admin promotion SQL from the README in Supabase SQL Editor.";
  }
  if (lower.includes("could not find the function") || lower.includes("does not exist") || lower.includes("schema cache")) {
    return "The Treasure Hunt database schema may not be installed yet. Run supabase/schema.sql in your Supabase SQL Editor, then try again.";
  }
  if (lower.includes("invalid login credentials")) {
    return "Incorrect admin email or password. Check the user under Supabase Authentication → Users.";
  }
  return `Admin access check failed: ${message}`;
}

async function rpc<T = unknown>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  if (!supabase) throw new Error("Supabase is not connected yet. Add your project URL and anon key.");
  const { data, error } = await supabase.rpc(name, args);
  if (error) throw error;
  return data as T;
}

function App() {
  const [view, setView] = useState<View>("home");
  const [notice, setNotice] = useState<{ type: "success" | "error" | "info"; text: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [leaderboard, setLeaderboard] = useState<Leader[]>([]);
  const [registrationId, setRegistrationId] = useState("");
  const [sessionToken, setSessionToken] = useState(() => sessionStorage.getItem("digital-iq-team-session") || "");
  const [teamState, setTeamState] = useState<TeamState | null>(null);
  const [answer, setAnswer] = useState("");
  const [adminEmail, setAdminEmail] = useState("");
  const [adminPassword, setAdminPassword] = useState("");
  const [adminSignedIn, setAdminSignedIn] = useState(false);
  const [adminTab, setAdminTab] = useState<"overview" | "teams" | "checkpoints" | "codes" | "leaderboard" | "settings">("overview");
  const [teams, setTeams] = useState<TeamRow[]>([]);
  const [students, setStudents] = useState<StudentRow[]>([]);
  const [checkpoints, setCheckpoints] = useState<Checkpoint[]>([]);
  const [routeCodes, setRouteCodes] = useState<RouteCodeRow[]>([]);
  const [codeDrafts, setCodeDrafts] = useState<Record<string, string>>({});
  const [routeCodeLoadError, setRouteCodeLoadError] = useState("");
  const [gameEnabled, setGameEnabled] = useState(false);
  const [leaderboardPublished, setLeaderboardPublished] = useState(true);
  const [checkpointName, setCheckpointName] = useState("");
  const [checkpointClue, setCheckpointClue] = useState("");
  const [studentCsvFile, setStudentCsvFile] = useState<File | null>(null);
  const [studentSearch, setStudentSearch] = useState("");
  const [selectedStudent1, setSelectedStudent1] = useState("");
  const [selectedStudent2, setSelectedStudent2] = useState("");
  const [newTeamName, setNewTeamName] = useState("");

  const isAdminView = view === "admin";
  const connected = isSupabaseConfigured && Boolean(supabase);

  const refreshLeaderboard = async () => {
    try {
      const data = await rpc<Leader[]>("public_leaderboard");
      setLeaderboard(Array.isArray(data) ? data : []);
    } catch {
      setLeaderboard([]);
    }
  };

  const refreshTeamState = async (token: string) => {
    const data = await rpc<TeamState>("team_get_state", { p_session_token: token });
    setTeamState(data);
  };

  const refreshAdminData = async () => {
    const [teamData, studentData, checkpointData, settings] = await Promise.all([
      rpc<TeamRow[]>("admin_list_teams"),
      rpc<StudentRow[]>("admin_list_students"),
      rpc<Checkpoint[]>("admin_list_checkpoints"),
      rpc<{ game_enabled?: boolean; leaderboard_published?: boolean }>("admin_get_settings"),
    ]);
    setTeams(Array.isArray(teamData) ? teamData : []);
    setStudents(Array.isArray(studentData) ? studentData : []);
    setCheckpoints(Array.isArray(checkpointData) ? checkpointData : []);
    try {
      const routeCodeData = await rpc<RouteCodeRow[]>("admin_list_route_codes");
      const nextRouteCodes = Array.isArray(routeCodeData) ? routeCodeData : [];
      setRouteCodes(nextRouteCodes);
      setCodeDrafts(Object.fromEntries(nextRouteCodes.map((route) => [route.id, route.physical_code || ""])));
      setRouteCodeLoadError("");
    } catch (error) {
      setRouteCodes([]);
      setCodeDrafts({});
      setRouteCodeLoadError(readErrorMessage(error));
    }
    setGameEnabled(Boolean(settings?.game_enabled));
    setLeaderboardPublished(settings?.leaderboard_published !== false);
    await refreshLeaderboard();
  };

  useEffect(() => {
    void refreshLeaderboard();
    if (sessionToken) {
      void refreshTeamState(sessionToken).catch(() => {
        sessionStorage.removeItem("digital-iq-team-session");
        setSessionToken("");
        setTeamState(null);
      });
    }
    if (supabase) {
      const supabaseClient = supabase;
      void supabaseClient.auth.getSession().then(async ({ data }) => {
        if (!data.session) return;
        try {
          await refreshAdminData();
          setAdminSignedIn(true);
        } catch (error) {
          setAdminSignedIn(false);
          await supabaseClient.auth.signOut();
          showNotice("error", describeAdminAccessError(error));
        }
      });
    }
    // The initial restore is intentionally run once when the app opens.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    if (!connected) return;
    // Poll the public RPC: it works without exposing team rows through public table policies.
    const interval = window.setInterval(() => void refreshLeaderboard(), 15000);
    return () => window.clearInterval(interval);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [connected]);

  const showNotice = (type: "success" | "error" | "info", text: string) => {
    setNotice({ type, text });
    window.setTimeout(() => setNotice((current) => current?.text === text ? null : current), 5200);
  };

  const handleTeamLogin = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    try {
      const result = await rpc<{ ok?: boolean; session_token?: string; state?: TeamState; message?: string }>("team_login", { p_registration_id: registrationId.trim() });
      if (!result?.ok || !result.session_token) throw new Error(result?.message || "That Registration ID could not be verified.");
      sessionStorage.setItem("digital-iq-team-session", result.session_token);
      setSessionToken(result.session_token);
      setTeamState(result.state || null);
      setRegistrationId("");
      showNotice("success", "Team access verified. Your hunt is ready.");
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Unable to sign in.");
    } finally { setBusy(false); }
  };

  const handleStart = async () => {
    if (!sessionToken) return;
    setBusy(true);
    try {
      const state = await rpc<TeamState>("team_start", { p_session_token: sessionToken });
      setTeamState(state);
      showNotice("success", "Hunt started. Your progress is saved automatically.");
    } catch (error) {
      // Supabase/PostgREST errors are structured objects, not always Error instances.
      // Show the server message so organisers can identify why a start was rejected.
      showNotice("error", readErrorMessage(error));
    } finally { setBusy(false); }
  };

  const handleSubmitAnswer = async (event: FormEvent) => {
    event.preventDefault();
    if (!sessionToken || !answer.trim()) return;
    setBusy(true);
    try {
      const result = await rpc<{ ok?: boolean; message?: string; state?: TeamState }>("team_submit_answer", {
        p_session_token: sessionToken,
        p_answer: answer.trim(),
      });
      if (!result?.ok) {
        showNotice("error", result?.message || "That code is not correct. Try again.");
      } else {
        setTeamState(result.state || null);
        setAnswer("");
        showNotice("success", result.message || "Checkpoint completed. Next clue unlocked!");
        await refreshLeaderboard();
      }
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Could not submit the answer.");
    } finally { setBusy(false); }
  };

  const handleTeamLogout = () => {
    sessionStorage.removeItem("digital-iq-team-session");
    setSessionToken("");
    setTeamState(null);
    setAnswer("");
    showNotice("info", "You have left the team session. Your saved progress remains on the server.");
  };

  const handleAdminLogin = async (event: FormEvent) => {
    event.preventDefault();
    if (!supabase) return showNotice("error", "Connect Supabase before using the admin panel.");
    setBusy(true);
    setAdminSignedIn(false);
    try {
      const { error } = await supabase.auth.signInWithPassword({ email: adminEmail.trim(), password: adminPassword });
      if (error) throw error;
      // Do not show the admin dashboard until the server confirms this user has admin privileges.
      await refreshAdminData();
      setAdminSignedIn(true);
      setAdminPassword("");
      showNotice("success", "Admin session authenticated.");
    } catch (error) {
      setAdminSignedIn(false);
      await supabase.auth.signOut();
      showNotice("error", describeAdminAccessError(error));
    } finally { setBusy(false); }
  };

  const handleAdminLogout = async () => {
    if (supabase) await supabase.auth.signOut();
    setAdminSignedIn(false);
    setTeams([]);
  };

  const importStudents = async () => {
    if (!studentCsvFile) return showNotice("error", "Choose the student registration CSV first.");
    setBusy(true);
    try {
      const rows = parseCSV(await studentCsvFile.text());
      if (rows.length < 2) throw new Error("CSV must include a header row and at least one student.");
      const headers = rows[0].map((h) => h.replace(/^\uFEFF/, "").toLowerCase().replace(/[^a-z0-9]+/g, "_"));
      const required = ["registration_id", "full_name", "mobile", "department", "year"];
      const index = (key: string) => headers.indexOf(key);
      const missing = required.filter((key) => index(key) < 0);
      if (missing.length) throw new Error("Missing CSV columns: " + missing.join(", "));

      const batch = rows.slice(1).map((row, rowIndex) => {
        const student = {
          registration_id: (row[index("registration_id")] || "").trim().toUpperCase(),
          full_name: (row[index("full_name")] || "").trim(),
          mobile: (row[index("mobile")] || "").trim(),
          department: (row[index("department")] || "").trim(),
          year: (row[index("year")] || "").trim(),
        };
        const missingFields = ["registration_id", "full_name", "mobile"].filter((key) => !student[key as keyof typeof student]);
        if (missingFields.length) throw new Error(`CSV data row ${rowIndex + 1} is missing: ${missingFields.join(", ")}.`);
        return student;
      });
      if (!batch.length) throw new Error("The CSV contains no student rows.");
      const ids = batch.map((student) => student.registration_id);
      if (new Set(ids).size !== ids.length) throw new Error("The CSV contains duplicate Registration IDs.");
      const result = await rpc<{ imported_count?: number }>("admin_import_students", { p_students: batch });
      await refreshAdminData();
      showNotice("success", `${result?.imported_count ?? batch.length} student record(s) imported or updated. Existing team assignments are preserved.`);
      setStudentCsvFile(null);
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Student CSV import failed.");
    } finally { setBusy(false); }
  };

  const createTeamFromStudents = async () => {
    if (!selectedStudent1 || !selectedStudent2) return showNotice("error", "Select exactly two registered students.");
    if (selectedStudent1 === selectedStudent2) return showNotice("error", "Choose two different students.");
    setBusy(true);
    try {
      const result = await rpc<{ ok?: boolean; team_name?: string }>("admin_create_team_from_students", {
        p_registration_ids: [selectedStudent1, selectedStudent2],
        p_team_name: newTeamName.trim() || null,
      });
      await refreshAdminData();
      setSelectedStudent1("");
      setSelectedStudent2("");
      setNewTeamName("");
      showNotice("success", `Team "${result?.team_name || "New team"}" created with two registered students.`);
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Could not create the team.");
    } finally { setBusy(false); }
  };

  const generateRoutes = async () => {
    setBusy(true);
    try {
      await rpc<Array<Record<string, unknown>>>("admin_generate_routes", { p_levels_per_team: 5 });
      await refreshAdminData();
      setAdminTab("codes");
      showNotice("success", "Team routes generated. One shared code per destination is ready to edit in this tab.");
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Could not generate routes.");
    } finally { setBusy(false); }
  };

  const saveRouteCode = async (route: RouteCodeRow) => {
    const physicalCode = (codeDrafts[route.id] || "").trim().toUpperCase();
    if (!/^[A-Z0-9-]{3,32}$/.test(physicalCode)) {
      showNotice("error", "Access code must be 3–32 characters using letters, numbers or hyphens.");
      return;
    }
    setBusy(true);
    try {
      await rpc("admin_update_location_code", {
        p_checkpoint_id: route.id,
        p_physical_code: physicalCode,
      });
      setRouteCodes((current) => current.map((item) => item.id === route.id ? { ...item, physical_code: physicalCode } : item));
      setCodeDrafts((current) => ({ ...current, [route.id]: physicalCode }));
      showNotice("success", `One shared code saved for ${route.location_name}. All teams visiting this location use it.`);
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Could not save access code.");
    } finally { setBusy(false); }
  };

  const downloadRouteCodes = () => {
    if (!routeCodes.length) return showNotice("error", "Generate routes before downloading access codes.");
    const missing = routeCodes.filter((route) => !(route.physical_code || "").trim());
    if (missing.length) return showNotice("error", `Save an access code for all destination rows first (${missing.length} missing).`);
    const unsaved = routeCodes.filter((route) =>
      (codeDrafts[route.id] ?? route.physical_code ?? "").trim().toUpperCase() !== (route.physical_code || "").trim().toUpperCase()
    );
    if (unsaved.length) return showNotice("error", `Save your ${unsaved.length} edited code(s) before downloading the CSV.`);
    downloadCSV(routeCodes.map((route) => ({
      location_name: route.location_name,
      clue_text: route.clue_text,
      physical_code: route.physical_code,
      teams_assigned: route.team_count,
    })), "digital-iq-location-access-codes.csv");
    showNotice("success", "One-code-per-location CSV downloaded. Each location appears only once.");
  };

  const addCheckpoint = async (event: FormEvent) => {
    event.preventDefault();
    if (!checkpointName.trim() || !checkpointClue.trim()) return;
    setBusy(true);
    try {
      await rpc("admin_add_checkpoint", {
        p_location_name: checkpointName.trim(),
        p_clue_text: checkpointClue.trim(),
        p_is_start: false,
      });
      setCheckpointName("");
      setCheckpointClue("");
      await refreshAdminData();
      showNotice("success", "Checkpoint saved.");
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Could not save checkpoint.");
    } finally { setBusy(false); }
  };

  const updateSetting = async (key: "game_enabled" | "leaderboard_published", value: boolean) => {
    const nextGame = key === "game_enabled" ? value : gameEnabled;
    const nextPublished = key === "leaderboard_published" ? value : leaderboardPublished;
    setBusy(true);
    try {
      await rpc("admin_update_settings", {
        p_game_enabled: nextGame,
        p_leaderboard_published: nextPublished,
      });
      setGameEnabled(nextGame);
      setLeaderboardPublished(nextPublished);
      showNotice("success", "Event settings updated.");
      await refreshLeaderboard();
    } catch (error) {
      showNotice("error", error instanceof Error ? error.message : "Could not update settings.");
    } finally { setBusy(false); }
  };

  const availableStudents = useMemo(() => students.filter((student) => !student.team_id), [students]);
  const matchingStudents = useMemo(() => {
    const query = studentSearch.trim().toLowerCase();
    const matched = availableStudents.filter((student) =>
      !query ||
      student.full_name.toLowerCase().includes(query) ||
      student.registration_id.toLowerCase().includes(query) ||
      (student.department || "").toLowerCase().includes(query)
    );
    const selected = [selectedStudent1, selectedStudent2]
      .map((id) => availableStudents.find((student) => student.registration_id === id))
      .filter((student): student is StudentRow => Boolean(student));
    return [...matched, ...selected.filter((student) => !matched.some((item) => item.registration_id === student.registration_id))];
  }, [availableStudents, studentSearch, selectedStudent1, selectedStudent2]);
  const completedCount = useMemo(() => teams.filter((team) => team.status === "completed").length, [teams]);
  const activeCount = useMemo(() => teams.filter((team) => team.status === "in_progress").length, [teams]);
  const sortedTeams = useMemo(() => [...teams].sort((a, b) => {
    const aDone = a.status === "completed" ? 0 : 1;
    const bDone = b.status === "completed" ? 0 : 1;
    if (aDone !== bDone) return aDone - bDone;
    if (aDone === 0) return (a.total_seconds ?? Number.MAX_SAFE_INTEGER) - (b.total_seconds ?? Number.MAX_SAFE_INTEGER);
    return (b.current_level ?? 0) - (a.current_level ?? 0);
  }), [teams]);

  return (
    <div className="app-shell">
      <div className="ambient ambient-one" />
      <div className="ambient ambient-two" />
      <header className="topbar">
        <button className="brand" onClick={() => setView("home")} aria-label="Go to home">
          <span className="brand-mark"><Cpu size={22} /></span>
          <span><strong>DIGITAL<span>IQ</span></strong><small>COMPUTER LITERACY DAY</small></span>
        </button>
        <nav className="top-nav">
          <button className={view === "home" ? "nav-link active" : "nav-link"} onClick={() => setView("home")}>Hunt</button>
          <button className={view === "leaderboard" ? "nav-link active" : "nav-link"} onClick={() => { setView("leaderboard"); void refreshLeaderboard(); }}>Leaderboard</button>
          <button className={view === "admin" ? "nav-link active" : "nav-link"} onClick={() => setView("admin")}>Admin <LockKeyhole size={13} /></button>
        </nav>
        <div className="connection-pill"><span className={connected ? "status-dot live" : "status-dot"} />{connected ? "SYSTEM CONNECTED" : "SETUP REQUIRED"}</div>
      </header>

      {notice && <div className={`toast ${notice.type}`}><span>{notice.type === "success" ? <CheckCircle2 size={17} /> : notice.type === "error" ? <X size={17} /> : <Activity size={17} />}</span>{notice.text}<button onClick={() => setNotice(null)} aria-label="Dismiss"><X size={15} /></button></div>}

      <main className="main-content">
        {view === "home" && (
          <>
            <section className="hero-grid">
              <div className="hero-copy">
                <div className="eyebrow"><span className="eyebrow-line" /> DIGITAL IQ 2026 <span className="eyebrow-tag">FIELD OPERATION 01</span></div>
                <h1>THE CAMPUS IS<br /><em>YOUR PLAYGROUND.</em></h1>
                <p className="hero-description">Start at the canteen. Solve a riddle, find the campus location, discover its hidden code, and enter it to unlock the next riddle.</p>
                <div className="hero-actions">
                  <button className="primary-button" onClick={() => document.getElementById("team-access")?.scrollIntoView({ behavior: "smooth" })}>ENTER THE HUNT <ArrowRight size={17} /></button>
                  <button className="text-button" onClick={() => { setView("leaderboard"); void refreshLeaderboard(); }}>VIEW LEADERBOARD <Trophy size={15} /></button>
                </div>
                <div className="hero-facts">
                  <div><Users size={16} /><span>2 PLAYERS / TEAM</span></div>
                  <div><MapPin size={16} /><span>PHYSICAL CHECKPOINTS</span></div>
                  <div><ShieldCheck size={16} /><span>ONE-WAY PROGRESS</span></div>
                </div>
              </div>
              <div className="hero-visual">
                <div className="orbit orbit-a" /><div className="orbit orbit-b" />
                <div className="radar-grid" />
                <div className="radar-core"><Cpu size={58} strokeWidth={1.15} /><span>TRACE<br />THE SIGNAL</span></div>
                <div className="radar-node node-a"><MapPin size={17} /><small>01 / CANTEEN</small></div>
                <div className="radar-node node-b"><KeyRound size={17} /><small>02 / UNKNOWN</small></div>
                <div className="radar-node node-c"><Flag size={17} /><small>FINAL / VAULT</small></div>
                <div className="visual-label"><span className="pulse" /> SIGNAL DETECTED <b>● ● ●</b></div>
                <div className="visual-coordinates">11°48' N&nbsp;&nbsp; 76°00' E<br />CAMPUS NETWORK // ACTIVE</div>
              </div>
            </section>

            {!connected && <section className="setup-banner"><WifiOff size={20} /><div><strong>Supabase connection pending</strong><p>The interface is ready, but live logins, teams, timers and leaderboard will work after you add your Supabase keys and run the SQL setup.</p></div><a href="https://supabase.com/dashboard" target="_blank" rel="noreferrer">OPEN SUPABASE <ArrowRight size={14} /></a></section>}

            <section className="content-grid">
              <div className="access-panel panel" id="team-access">
                <div className="panel-heading"><div><span className="section-kicker">AUTHORIZED TEAMS ONLY</span><h2>Team access</h2></div><span className="icon-square"><KeyRound size={18} /></span></div>
                {teamState ? (
                  <div className="team-session">
                    <div className="team-welcome"><span className="success-icon"><Check size={16} /></span><div><small>ACCESS VERIFIED · REGISTRATION MATCHED</small><h3>{teamState.team_name || "Your team"}</h3><small>{[teamState.participant_1_name, teamState.participant_2_name].filter(Boolean).join(" + ")}</small></div></div>
                    {teamState.is_completed ? (
                      <div className="completed-state"><Trophy size={28} /><h3>Hunt completed!</h3><p>Your time has been recorded. Check the leaderboard for your rank.</p><button className="secondary-button" onClick={handleTeamLogout}>EXIT SESSION</button></div>
                    ) : !teamState.is_started ? (
                      <div className="start-state"><p>Your team is verified. Be at the Canteen starting point. When the coordinator enables the hunt, press Start here to receive your first riddle. Your progress will be saved on the server.</p><button className="primary-button full" disabled={busy || !teamState.game_enabled} onClick={() => void handleStart()}>{busy ? "STARTING..." : teamState.game_enabled ? "START THE HUNT" : "WAIT FOR THE ORGANISER"} <ArrowRight size={16} /></button>{!teamState.game_enabled && <small className="muted">The admin has not enabled the game yet.</small>}</div>
                    ) : (
                      <div className="active-level">
                        <div className="level-line"><span>TASK {teamState.current_level} / {teamState.total_levels}</span><span className="live-label"><span className="pulse" /> IN PROGRESS</span></div>
                        <h3>SOLVE THE RIDDLE</h3>
                        <p className="clue-text">{teamState.clue_text || "Your next clue is being prepared by the organiser."}</p>
                        <form onSubmit={(e) => void handleSubmitAnswer(e)} className="answer-form">
                          <label htmlFor="physical-code">ENTER THE SECRET CODE FOUND AT THE LOCATION</label>
                          <div className="input-with-button"><input id="physical-code" value={answer} onChange={(e) => setAnswer(e.target.value)} placeholder="Type the code found at the location" autoComplete="off" /><button type="submit" className="primary-button" disabled={busy || !answer.trim()}>{busy ? "CHECKING..." : "VERIFY"} <ChevronRight size={16} /></button></div>
                        </form>
                        <div className="progress-track"><span style={{ width: `${Math.max(0, Math.min(100, (((teamState.current_level || 1) - 1) / (teamState.total_levels || 5)) * 100))}%` }} /></div>
                        <div className="progress-caption"><span>PROGRESS SAVED AUTOMATICALLY</span><button onClick={() => void refreshTeamState(sessionToken)}><RefreshCw size={12} /> REFRESH</button></div>
                      </div>
                    )}
                    <div className="session-footer"><span><ShieldCheck size={14} /> Progress stays saved if you close the browser.</span><button onClick={handleTeamLogout}>LOG OUT</button></div>
                  </div>
                ) : (
                  <form onSubmit={(e) => void handleTeamLogin(e)} className="login-form">
                    <p>Enter either teammate's existing Computer Literacy Day Registration ID. Both students' IDs open the same team.</p>
                    <label htmlFor="registration-id">PARTICIPANT REGISTRATION ID</label>
                    <div className="code-input-wrap"><KeyRound size={17} /><input id="registration-id" value={registrationId} onChange={(e) => setRegistrationId(e.target.value.trimStart().toUpperCase())} placeholder="E.G. DIQ26-736EBE" maxLength={40} autoComplete="off" /></div>
                    <button type="submit" className="primary-button full" disabled={busy || !registrationId.trim() || !connected}>{busy ? "VERIFYING ID..." : "LOGIN WITH REGISTRATION ID"} <ArrowRight size={16} /></button>
                    {!connected && <small className="muted">Waiting for the organiser to connect the game database.</small>}
                    <div className="form-note"><LockKeyhole size={13} /> Use either teammate’s existing Computer Literacy Day Registration ID.</div>
                  </form>
                )}
              </div>

              <div className="side-column">
                <div className="how-panel panel">
                  <div className="panel-heading"><div><span className="section-kicker">THE MISSION</span><h2>How it works</h2></div><Compass size={21} className="subtle-icon" /></div>
                  <div className="steps">
                    <div className="step"><span>01</span><div><b>Decode</b><p>Read the clue on your screen and solve the riddle.</p></div></div>
                    <div className="step"><span>02</span><div><b>Explore</b><p>Find the real campus location and search for your team's hidden code.</p></div></div>
                    <div className="step"><span>03</span><div><b>Unlock</b><p>Submit the code. A correct answer reveals your next destination.</p></div></div>
                  </div>
                </div>
                <div className="notice-card"><Sparkles size={17} /><p><b>Think beyond the obvious.</b> Some clues may use binary, logic, ciphers or computer science concepts.</p></div>
              </div>
            </section>
          </>
        )}

        {view === "leaderboard" && (
          <section className="inner-page">
            <div className="page-title"><div><span className="section-kicker">LIVE COMPETITION</span><h1>THE <em>LEADERBOARD.</em></h1><p>Only teams that finish every checkpoint appear in the final rankings.</p></div><button className="secondary-button" onClick={() => void refreshLeaderboard()}><RefreshCw size={15} /> REFRESH</button></div>
            <div className="leaderboard-panel panel">
              <div className="leaderboard-head"><Trophy size={19} /><span>FINAL RANKINGS</span><small>{leaderboard.length} FINISHERS</small></div>
              {leaderboard.length ? (
                <div className="leader-list">
                  {leaderboard.map((item, index) => (
                    <div className={`leader-row ${index < 3 ? "top-three" : ""}`} key={item.team_id || item.team_name}>
                      <span className={`rank-number rank-${index + 1}`}>{String(index + 1).padStart(2, "0")}</span>
                      <span className="rank-medal">{index === 0 ? "✦" : index === 1 ? "◇" : index === 2 ? "△" : "—"}</span>
                      <strong>{item.team_name}</strong>
                      <span className="finish-label"><CheckCircle2 size={13} /> FINISHED</span>
                      <b className="rank-time">{prettyTime(item.total_seconds)}</b>
                    </div>
                  ))}
                </div>
              ) : <div className="empty-state"><Trophy size={34} /><h3>No finishers yet</h3><p>The leaderboard will populate as teams complete all checkpoints.</p></div>}
              <div className="leaderboard-foot"><span><Activity size={14} /> RANKED BY TOTAL COMPLETION TIME</span><span>LOWEST TIME WINS</span></div>
            </div>
          </section>
        )}

        {view === "admin" && (
          <section className="inner-page admin-page">
            {!adminSignedIn ? (
              <div className="admin-login panel">
                <div className="admin-lock"><LockKeyhole size={25} /></div>
                <span className="section-kicker">RESTRICTED ACCESS</span><h1>ADMIN <em>CONTROL.</em></h1>
                <p>Sign in with the administrator account created in your Supabase project.</p>
                <form onSubmit={(e) => void handleAdminLogin(e)}>
                  <label htmlFor="admin-email">ADMIN EMAIL</label><input id="admin-email" type="email" value={adminEmail} onChange={(e) => setAdminEmail(e.target.value)} placeholder="admin@example.com" required />
                  <label htmlFor="admin-password">PASSWORD</label><input id="admin-password" type="password" value={adminPassword} onChange={(e) => setAdminPassword(e.target.value)} placeholder="Your password" required />
                  <button className="primary-button full" type="submit" disabled={busy || !connected}>{busy ? "AUTHENTICATING..." : "SIGN IN TO ADMIN"} <ArrowRight size={16} /></button>
                </form>
                {!connected && <div className="inline-warning"><WifiOff size={15} /> Connect Supabase to activate administrator access.</div>}
              </div>
            ) : (
              <div className="admin-layout">
                <div className="admin-titlebar"><div><span className="section-kicker">EVENT OPERATIONS</span><h1>ADMIN <em>CONTROL.</em></h1></div><button className="secondary-button" onClick={() => void handleAdminLogout()}>SIGN OUT</button></div>
                <div className="admin-tabs">
                  {([
                    ["overview", "Overview"], ["teams", "Teams & import"], ["checkpoints", "Checkpoints"], ["codes", "Access codes"], ["leaderboard", "Leaderboard"], ["settings", "Game controls"],
                  ] as const).map(([key, label]) => <button key={key} className={adminTab === key ? "selected" : ""} onClick={() => setAdminTab(key)}>{label}</button>)}
                </div>
                {adminTab === "overview" && (
                  <>
                    <div className="stats-grid">
                      <div className="stat-card"><Users size={18} /><small>REGISTERED TEAMS</small><strong>{teams.length}</strong></div>
                      <div className="stat-card"><Activity size={18} /><small>IN PROGRESS</small><strong>{activeCount}</strong></div>
                      <div className="stat-card"><Trophy size={18} /><small>COMPLETED</small><strong>{completedCount}</strong></div>
                      <div className="stat-card"><MapPin size={18} /><small>CHECKPOINTS</small><strong>{checkpoints.length}</strong></div>
                    </div>
                    <div className="admin-grid-two">
                      <div className="panel admin-card"><div className="panel-heading"><div><span className="section-kicker">QUICK ACTION</span><h2>Generate routes</h2></div><Compass size={20} /></div><p>Canteen is the fixed starting point. Each team gets five randomized destination riddles after the start. Canteen itself is not a task or code checkpoint.</p><button className="primary-button" onClick={() => void generateRoutes()} disabled={busy || teams.length === 0 || checkpoints.filter((point) => !point.is_start).length < 5}>GENERATE TEAM ROUTES <Sparkles size={15} /></button><small className="muted">Generate routes first, then edit codes in Access codes and download the final CSV before printing.</small></div>
                      <div className="panel admin-card"><div className="panel-heading"><div><span className="section-kicker">EVENT STATUS</span><h2>Game availability</h2></div><span className={gameEnabled ? "live-badge" : "off-badge"}>{gameEnabled ? "ENABLED" : "DISABLED"}</span></div><p>Control whether teams can start or continue the hunt. Keep it disabled until the event is ready.</p><button className={gameEnabled ? "danger-button" : "primary-button"} onClick={() => void updateSetting("game_enabled", !gameEnabled)} disabled={busy}>{gameEnabled ? "DISABLE GAME" : "ENABLE GAME"}</button></div>
                    </div>
                    <div className="panel table-panel"><div className="panel-heading"><div><span className="section-kicker">RECENT ACTIVITY</span><h2>Team progress</h2></div><button className="mini-button" onClick={() => void refreshAdminData()}><RefreshCw size={13} /> REFRESH</button></div><TeamTable teams={sortedTeams.slice(0, 8)} /></div>
                  </>
                )}
                {adminTab === "teams" && (
                  <div className="panel admin-card"><div className="panel-heading"><div><span className="section-kicker">REGISTRATION MANAGEMENT</span><h2>Student import & team creation</h2></div><Upload size={20} /></div>
                    <p>Upload the CSV exported from the Computer Literacy Day registration portal. Each row is one registered student; the admin will pair two students to form a Treasure Hunt team.</p>
                    <div className="csv-spec"><b>Required student CSV headers</b><code>registration_id, full_name, mobile, department, year</code><button className="text-button" onClick={() => downloadCSV([{registration_id:"DIQ26-736EBE",full_name:"Student One",mobile:"9876543210",department:"Computer Science",year:"3rd Year"}], "digital-iq-student-import-template.csv")}><Download size={14} /> DOWNLOAD TEMPLATE</button></div>
                    <div className="upload-zone"><Upload size={25} /><strong>{studentCsvFile ? studentCsvFile.name : "Choose student registration CSV"}</strong><small>CSV format · one row per registered student</small><label className="file-button">BROWSE FILE<input key={studentCsvFile ? studentCsvFile.name : "student-csv-empty"} type="file" accept=".csv,text/csv" onChange={(e) => setStudentCsvFile(e.target.files?.[0] || null)} /></label></div>
                    <button className="primary-button" onClick={() => void importStudents()} disabled={busy || !studentCsvFile}>IMPORT STUDENT REGISTRATIONS <ArrowRight size={15} /></button>
                    <div className="roster-counts"><span><b>{students.length}</b> imported students</span><span><b>{availableStudents.length}</b> not yet assigned</span><span><b>{teams.length}</b> teams created</span></div>
                    <div className="team-builder">
                      <div className="panel-heading"><div><span className="section-kicker">TEAM FORMATION</span><h2>Create a two-member team</h2></div><Users size={20} /></div>
                      <p>Search the uploaded student list and select two different students. Each student can belong to only one team.</p>
                      <label htmlFor="student-search">SEARCH STUDENTS</label>
                      <input id="student-search" className="student-search" value={studentSearch} onChange={(e) => setStudentSearch(e.target.value)} placeholder="Search by name, Registration ID or department" />
                      <label htmlFor="new-team-name">TEAM NAME <span className="optional-label">(OPTIONAL)</span></label>
                      <input id="new-team-name" className="student-search" value={newTeamName} onChange={(e) => setNewTeamName(e.target.value)} placeholder="Leave blank to use both names" />
                      <div className="student-select-grid">
                        <div><label htmlFor="student-one">PARTICIPANT 1</label><select id="student-one" value={selectedStudent1} onChange={(e) => { setSelectedStudent1(e.target.value); if (e.target.value === selectedStudent2) setSelectedStudent2(""); }}><option value="">Select first student</option>{matchingStudents.map((student) => <option key={student.registration_id} value={student.registration_id}>{student.full_name} · {student.registration_id}</option>)}</select></div>
                        <div><label htmlFor="student-two">PARTICIPANT 2</label><select id="student-two" value={selectedStudent2} onChange={(e) => setSelectedStudent2(e.target.value)}><option value="">Select second student</option>{matchingStudents.filter((student) => student.registration_id !== selectedStudent1).map((student) => <option key={student.registration_id} value={student.registration_id}>{student.full_name} · {student.registration_id}</option>)}</select></div>
                      </div>
                      <div className="selected-students">
                        <span>{students.find((student) => student.registration_id === selectedStudent1)?.full_name || "Participant 1 not selected"}</span>
                        <span>{students.find((student) => student.registration_id === selectedStudent2)?.full_name || "Participant 2 not selected"}</span>
                      </div>
                      <button className="primary-button full" onClick={() => void createTeamFromStudents()} disabled={busy || !selectedStudent1 || !selectedStudent2 || availableStudents.length < 2}>CREATE TWO-MEMBER TEAM <Users size={15} /></button>
                      {availableStudents.length < 2 && <small className="muted">Import at least two unassigned students to create a team.</small>}
                    </div>
                    <div className="table-panel embedded"><div className="panel-heading"><div><span className="section-kicker">TEAM ROSTER</span><h2>Created teams ({teams.length})</h2></div><button className="mini-button" onClick={() => void refreshAdminData()}><RefreshCw size={13} /> REFRESH</button></div><TeamTable teams={sortedTeams} /></div>
                    <div className="table-panel embedded"><div className="panel-heading"><div><span className="section-kicker">REGISTERED STUDENTS</span><h2>Imported student list ({students.length})</h2></div></div><StudentTable students={students} /></div>
                    <div className="warning-note"><ShieldCheck size={16} /><span>Students log in using either one of the two existing Registration IDs assigned to their team. No extra team access code is generated.</span></div>
                  </div>
                )}
                {adminTab === "checkpoints" && (
                  <div className="admin-grid-two align-start">
                    <div className="panel admin-card"><div className="panel-heading"><div><span className="section-kicker">ROUTE DESIGN</span><h2>Add checkpoint</h2></div><MapPin size={20} /></div>
                      <form className="checkpoint-form" onSubmit={(e) => void addCheckpoint(e)}><label>LOCATION NAME</label><input value={checkpointName} onChange={(e) => setCheckpointName(e.target.value)} placeholder="e.g. Library" required /><label>CLUE SHOWN TO TEAMS</label><textarea value={checkpointClue} onChange={(e) => setCheckpointClue(e.target.value)} placeholder="Write a challenging clue that leads to this location..." rows={5} required /><div className="fixed-start-note"><MapPin size={14} /> Teams begin at Canteen. The first riddle points to the next campus location.</div><button className="primary-button" type="submit" disabled={busy}>SAVE CHECKPOINT <Check size={15} /></button></form>
                      <div className="warning-note"><ShieldCheck size={16} /><span>Write a riddle that leads to this destination without naming it. Place the generated team-specific code at that physical location. Canteen is only the start point and gets no code slip.</span></div>
                    </div>
                    <div className="panel admin-card"><div className="panel-heading"><div><span className="section-kicker">AVAILABLE LOCATIONS</span><h2>Checkpoint library</h2></div><span className="count-pill">{checkpoints.length}</span></div>
                      {checkpoints.length ? checkpoints.map((point, i) => <div className="checkpoint-row" key={point.id || point.location_name}><span className="checkpoint-index">{String(i + 1).padStart(2, "0")}</span><div><b>{point.location_name}</b><p>{point.clue_text}</p></div>{point.is_start && <span className="start-pill">START</span>}</div>) : <div className="empty-small">No checkpoints added yet. Add Canteen as the start and at least five additional destination locations.</div>}
                      <button className="secondary-button full" onClick={() => void generateRoutes()} disabled={busy || teams.length === 0 || checkpoints.filter((point) => !point.is_start).length < 5}>GENERATE RANDOM ROUTES <Sparkles size={14} /></button>
                      <small className="muted">After generation, edit the team-specific physical codes in the Access codes tab before printing them.</small>
                    </div>
                  </div>
                )}
                {adminTab === "codes" && (
                  <div className="panel admin-card route-codes-panel">
                    <div className="panel-heading">
                      <div><span className="section-kicker">PHYSICAL CHECKPOINT CODES</span><h2>Edit location access codes</h2></div>
                      <KeyRound size={20} />
                    </div>
                    <p>Each campus location has exactly one physical code shared by every team that visits it. Teams still receive different randomized riddle routes. Edit the location code once here; all team routes update together. Canteen has no code.</p>
                    <div className="route-code-toolbar">
                      <span className="count-pill">{routeCodes.length} shared location codes</span>
                      <button className="secondary-button" onClick={downloadRouteCodes} disabled={!routeCodes.length}><Download size={14} /> DOWNLOAD FINAL CSV</button>
                      <button className="mini-button" onClick={() => void refreshAdminData()} disabled={busy}><RefreshCw size={13} /> REFRESH</button>
                    </div>
                    {routeCodeLoadError ? (
                      <div className="warning-note"><ShieldCheck size={16} /><span>Apply the latest supabase/schema.sql in Supabase SQL Editor to activate code editing. Details: {routeCodeLoadError}</span></div>
                    ) : routeCodes.length ? (
                      <div className="route-code-list">
                        {routeCodes.map((route) => (
                          <div className="route-code-card" key={route.id}>
                            <div className="route-code-info">
                              <div className="route-code-meta"><span>ONE PHYSICAL CODE · {route.team_count} TEAM(S) ASSIGNED</span><b>{route.location_name}</b></div>
                              <p>{route.clue_text}</p>
                            </div>
                            <div className="route-code-editor">
                              <div>
                                <label htmlFor={`physical-code-${route.id}`}>PHYSICAL ACCESS CODE</label>
                                <input
                                  id={`physical-code-${route.id}`}
                                  value={codeDrafts[route.id] ?? route.physical_code ?? ""}
                                  onChange={(e) => setCodeDrafts((current) => ({ ...current, [route.id]: e.target.value.toUpperCase().replace(/\s/g, "") }))}
                                  placeholder="Enter or edit code"
                                  maxLength={32}
                                  autoComplete="off"
                                />
                              </div>
                              <button
                                className="primary-button"
                                onClick={() => void saveRouteCode(route)}
                                disabled={busy || (codeDrafts[route.id] ?? route.physical_code ?? "").trim().toUpperCase() === (route.physical_code || "").toUpperCase()}
                              >SAVE CODE <Check size={14} /></button>
                            </div>
                          </div>
                        ))}
                      </div>
                    ) : (
                      <div className="empty-small">No destination codes are ready. Add campus locations and generate routes. Each location will appear once here.</div>
                    )}
                    <div className="warning-note"><ShieldCheck size={16} /><span>Save your edits, then download the final CSV. Print only one code slip per location and place it there for every team. Teams can follow different routes but use the same code when they reach the same location. Editing locks once any team has started the hunt.</span></div>
                  </div>
                )}

                {adminTab === "leaderboard" && (
                  <div className="panel table-panel"><div className="panel-heading"><div><span className="section-kicker">RACE RESULTS</span><h2>Leaderboard & timings</h2></div><button className="mini-button" onClick={() => void refreshAdminData()}><RefreshCw size={13} /> REFRESH</button></div><TeamTable teams={sortedTeams} detailed /><button className="secondary-button" onClick={() => downloadCSV(teams.map((team) => ({team_name:team.team_name,status:team.status,current_level:team.current_level,total_levels:team.total_levels,total_time:prettyTime(team.total_seconds)})), "digital-iq-team-results.csv")}><Download size={14} /> EXPORT RESULTS CSV</button></div>
                )}
                {adminTab === "settings" && (
                  <div className="panel admin-card settings-card"><span className="section-kicker">EVENT CONFIGURATION</span><h2>Game controls</h2>
                    <div className="setting-row"><div><b>Enable Treasure Hunt</b><p>Allows eligible teams to start and continue their game.</p></div><button className={gameEnabled ? "toggle on" : "toggle"} onClick={() => void updateSetting("game_enabled", !gameEnabled)} aria-label="Toggle game availability"><span /></button></div>
                    <div className="setting-row"><div><b>Publish public leaderboard</b><p>Show completed teams on the student-facing leaderboard.</p></div><button className={leaderboardPublished ? "toggle on" : "toggle"} onClick={() => void updateSetting("leaderboard_published", !leaderboardPublished)} aria-label="Toggle leaderboard visibility"><span /></button></div>
                    <div className="warning-note"><ShieldCheck size={16} /><span>Disabling the game blocks further gameplay submissions. It does not erase a team's saved progress or timing records.</span></div>
                  </div>
                )}
              </div>
            )}
          </section>
        )}
      </main>
      <footer className="footer"><span>© 2026 DIGITAL IQ · COMPUTER LITERACY DAY</span><span>BUILT FOR CURIOSITY <span className="footer-star">✦</span></span></footer>
    </div>
  );
}


function StudentTable({ students }: { students: StudentRow[] }) {
  if (!students.length) return <div className="empty-small">No student registrations imported yet.</div>;
  return (
    <div className="table-scroll"><table className="team-table student-table"><thead><tr><th>STUDENT</th><th>REGISTRATION ID</th><th>MOBILE</th><th>DEPARTMENT / YEAR</th><th>TEAM STATUS</th></tr></thead><tbody>
      {students.map((student) => <tr key={student.registration_id}>
        <td><b>{student.full_name}</b></td>
        <td className="mono">{student.registration_id}</td>
        <td className="mono">{student.mobile}</td>
        <td>{student.department || "—"}<small>{student.year || "—"}</small></td>
        <td><span className={student.team_id ? "status-tag done" : "status-tag waiting"}>{student.team_id ? student.team_name || "Assigned" : "Available"}</span></td>
      </tr>)}
    </tbody></table></div>
  );
}

function TeamTable({ teams, detailed = false }: { teams: TeamRow[]; detailed?: boolean }) {
  if (!teams.length) return <div className="empty-small">No teams have been created yet.</div>;
  return (
    <div className="table-scroll"><table className="team-table"><thead><tr><th>TEAM</th><th>STATUS</th><th>PROGRESS</th><th>TOTAL TIME</th>{detailed && <th>LEVEL TIMINGS</th>}</tr></thead><tbody>
      {teams.map((team) => <tr key={team.id}><td><b>{team.team_name}</b><small>IDs: {team.participant_1_registration_id || team.registration_id || "—"} & {team.participant_2_registration_id || "—"}</small><small>{team.participant_1_name || "Participant 1"} & {team.participant_2_name || "Participant 2"}</small></td><td><span className={`status-tag ${team.status === "completed" ? "done" : team.status === "in_progress" ? "running" : "waiting"}`}>{team.status || "registered"}</span></td><td>{team.current_level || 0} / {team.total_levels || 0}</td><td className="mono">{prettyTime(team.total_seconds)}</td>{detailed && <td><div className="level-times">{(team.levels || []).map((level) => <span key={level.level_number}>L{level.level_number}: {prettyTime(level.duration_seconds)}</span>)}</div></td>}</tr>)}
    </tbody></table></div>
  );
}

export default App;
