"use client";

import {
  type CSSProperties,
  type ReactNode,
  createContext,
  useCallback,
  useContext,
  useEffect,
  useRef,
  useState,
} from "react";
import { headline, privacyCopy } from "../../../lib/home/copy";
import { VideoEditor, type EditPhase, type VideoPlayback } from "./video-editor";
import { OpenHootIcon } from "../../site/openhoot-icon";
import {
  AppleGlyph,
  NAV_COPY,
  SiteFoot,
  SiteNav,
  useSiteLang,
  type Lang,
  type NavCopy,
} from "../../site/site-shell";

/**
 * The public hero: copy, the primary button and a Mac desktop that plays by itself.
 * The desktop is drawn at 1280×800 and scaled to fit, so every detail keeps macOS proportions.
 * Everything on it is illustration: no microphone, no network, no visitor data.
 */

const CANVAS_W = 1280;
/** Below this scale the windows stop being readable, so narrow screens crop the sides instead. */
const MIN_SCALE = 0.46;
/** Where the page simply scrolls: no pinned hero, no growing screen. Phones, windows too short to hold a
    lesson, and visitors who asked for less motion. */
const FLOW_QUERY = "(max-width: 720px), (max-height: 640px)";
const STILL_QUERY = `(prefers-reduced-motion: reduce), ${FLOW_QUERY}`;

type Word = { text: string; filler?: boolean };
/** `typed` is what lands in the app; `clean` is the tidy line the voice bar hands over, when the two differ. */
type Take = { said: Word[]; typed: string; clean?: string };

const w = (text: string): Word => ({ text });
const um = (text: string): Word => ({ text, filler: true });

/** Dictation, in the place it is used most: a reply. Said in one breath, typed as a proper email. */
const MAIL_TAKE: Take = {
  said: [
    um("hey"),
    w("Jonah,"),
    um("um,"),
    w("the"),
    w("contract"),
    w("looks"),
    w("good,"),
    um("uh,"),
    w("I'll"),
    w("sign"),
    w("it"),
    w("tomorrow"),
    w("morning,"),
    w("thanks"),
  ],
  typed: "Hi Jonah,\n\nThe contract looks good. I'll sign it tomorrow morning.\n\nThanks!",
  clean: "Hi Jonah, the contract looks good. I'll sign it tomorrow morning. Thanks!",
};
/** The opening task: one sentence, two apps. Said once, and both things are done. */
const DUO_TAKE: Take = {
  said: [
    um("okay,"),
    w("tell"),
    w("Priya"),
    w("the"),
    w("design"),
    w("review"),
    w("is"),
    w("Thursday"),
    w("at"),
    w("two,"),
    um("uh,"),
    w("and"),
    w("put"),
    w("it"),
    w("on"),
    w("my"),
    w("calendar"),
  ],
  typed: "Tell Priya the design review is Thursday at 2, and add it to my calendar",
};
const DUO_MESSAGE = "The design review is Thursday at 2 PM.";
const EVENT_TITLE = "Design review";
const VIDEO_TAKE: Take = {
  said: "cut the city shot and play it back".split(" ").map(w),
  typed: "Cut the city shot and play it back.",
};

const DAYS = ["Sun 6", "Mon 7", "Tue 8", "Wed 9", "Thu 10", "Fri 11", "Sat 12"];
const HOURS = ["10 AM", "11 AM", "Noon", "1 PM", "2 PM", "3 PM", "4 PM"];
/** day column, start hour (24h), length in hours */
const EVENTS: {
  day: number;
  start: number;
  hours: number;
  title: string;
  time: string;
  tone: string;
}[] = [
  { day: 1, start: 10, hours: 0.5, title: "Standup", time: "10 AM", tone: "blue" },
  { day: 2, start: 13, hours: 1, title: "1:1 with Maya", time: "1 PM", tone: "green" },
  { day: 3, start: 11, hours: 1.5, title: "QA sync", time: "11 AM", tone: "purple" },
  { day: 4, start: 10, hours: 1, title: "Launch", time: "10 AM", tone: "red" },
  { day: 5, start: 15, hours: 1, title: "Retro", time: "3 PM", tone: "orange" },
  { day: 1, start: 12, hours: 1, title: "Lunch with Jonah", time: "Noon", tone: "orange" },
  { day: 2, start: 10, hours: 1.5, title: "Focus: release notes", time: "10 AM", tone: "grey" },
  { day: 3, start: 14, hours: 1, title: "Support handoff", time: "2 PM", tone: "green" },
  { day: 5, start: 11, hours: 1, title: "Launch review", time: "11 AM", tone: "blue" },
  { day: 1, start: 15, hours: 1, title: "Pricing page copy", time: "3 PM", tone: "purple" },
];

type Intro = "boot" | "key" | "press" | "capsule" | "open" | "done";
/** `ready`: open and waiting, the waveform barely stirring. `listen`: speech is arriving and the bar reacts. */
type Bar = "ready" | "listen" | "think" | "write" | "hide";
type Out = { id: number; words: string[]; ms: number; gone: boolean };
type Mode = "type" | "task";
/** `duo` is Calendar and Messages on screen together, for the task that touches both. */
type Win = "mail" | "calendar" | "messages" | "video" | "duo";
/** What a finished task leaves under the island: what was made, where, and the detail worth checking. */
type Result = {
  tone: "calendar" | "video" | "data" | "message" | "map";
  title: string;
  rows: string[];
  action: string;
};
type Island = { state: "idle" | "work" | "done"; app: string; text: string; result?: Result };
type Cue =
  | "start"
  | "stop"
  | "task"
  | "word"
  | "filler"
  | "out"
  | "key"
  | "open"
  | "close"
  | "done"
  | "send"
  | "intro";

const BARS = 11;
/** Where the spoken words travel: a loose curve that ends at the voice bar's left edge. */
/** The spoken sentence rides this curve from the left edge of the screen into the voice bar. */
const FLOW_PATH = "M-80 612C70 548 170 712 310 694S470 723 584 723";
/** Canvas pixels per millisecond: slow enough to read, quick enough to feel like speech. */
const FLOW_SPEED = 0.88;
/** How much quicker than written the hero plays: every pause in its story is divided by this. */
const TEMPO = 1.55;
const APP_NAME: Record<Win, string> = {
  mail: "Mail",
  calendar: "Calendar",
  messages: "Messages",
  video: "Video Editor",
  duo: "Messages",
};
const IDLE: Island = { state: "idle", app: "", text: "" };
/** The demo shows the message and waits for a press on Send. */
const DUO_CONFIRM: Result = {
  tone: "message",
  title: "Send to Priya Shah?",
  rows: ["“" + DUO_MESSAGE + "”", "iMessage"],
  action: "Send",
};
const DUO_RESULT: Result = {
  tone: "calendar",
  title: "Message sent, event added",
  rows: [
    "To Priya Shah · “" + DUO_MESSAGE + "”",
    "Design review · Thursday, Dec 10 · 2:00 – 3:00 PM",
  ],
  action: "Open",
};
const VIDEO_RESULT: Result = {
  tone: "video",
  title: "Sea to Sky",
  rows: ["City clip removed", "Coast → Peaks · 4 seconds"],
  action: "Replay",
};

const STOP = Symbol("stop");
/** Thrown inside the story when scrolling moves it to another scene: the running beat is dropped at once. */
const RESTART = Symbol("restart");
/** `auto` is the self-playing loop above the fold; the others play one gesture each, chosen by scroll position. */
type Scene = "auto" | "type" | "task" | "page" | "out";
/** The page's words in each language it can be read in. What happens inside the demo screens stays as it is:
    the Mac in them is an English one. */
type ReachId =
  "mail" | "messages" | "calendar" | "reminders" | "notes" | "safari" | "finder" | "video" | "any";
type Copy = {
  nav: NavCopy;
  sub: (key: ReactNode) => ReactNode;
  get: {
    button: string;
    free: string;
    safe: string;
    assistant: string;
    agentHint: string;
    needs: string;
    chip: string;
  };
  lessons: Record<"type" | "task" | "page", { step: string; title: string; text: string }>;
  hint: { once: string; onceThen: string };
  demoDescription: string;
  stillDescription: string;
  listening: string;
  perks: Record<(typeof PERKS)[LessonKind][number], string>;
  reach: {
    title: string;
    line: string;
    taskLine: string;
    disclosure: string;
    apps: Record<
      ReachId,
      { name: string; say: string; field: string; ask: string; result: string }
    >;
  };
};
const COPY: Record<Lang, Copy> = {
  en: {
    nav: NAV_COPY.en,
    sub: (key) => (
      <>
        Tap {key} to dictate offline. <span>Double-tap to give Voice Assistant a task.</span>
      </>
    ),
    demoDescription:
      "This simulation shows Voice Assistant sending a message to Priya and adding a meeting to the calendar, a dictated email reply, then Voice Assistant cutting the city shot from a video and playing the edit.",
    stillDescription:
      "A dictated email reply says the contract looks good and will be signed tomorrow.",
    listening: "Dictating…",
    get: {
      button: "Download for Mac",
      free: "Free",
      assistant: "Voice Assistant",
      agentHint: "Voice Assistant requires Codex or Claude Code on your Mac.",
      safe: "Offline dictation",
      needs: "macOS 15+",
      chip: "Apple silicon",
    },
    lessons: {
      type: {
        step: "Dictation",
        title: "Tap once. Just talk.",
        text: "Tap again to finish, or hold the key while you speak and release to finish.",
      },
      task: {
        step: "Voice Assistant demo",
        title: "Total signups and draft a reply",
        text: "Double-tap right Option and ask for a signup update for Maya. Voice Assistant checks the spreadsheet and drafts a reply to Maya.",
      },
      page: {
        step: "Voice Assistant demo",
        title: "Reply and save the date",
        text: "Ask Voice Assistant to reply to the invitation and add dinner to Calendar. Check the reply before sending.",
      },
    },
    hint: { once: "Tap once", onceThen: "to start, once more to finish" },
    perks: {
      free: "Free",
      fast: "Offline dictation",
      lock: "Local speech models",
      assistant: "Voice Assistant",
      total: "Calculate totals",
      reply: "Draft replies",
      read: "Read the invite",
      confirm: "Confirm before sending",
      calendar: "Add to Calendar",
    },
    reach: {
      title: "Dictate or ask for help.",
      line: "Place the cursor in a text field, then say what you want to type.",
      taskLine: "Choose an app to see what you can ask Voice Assistant to do.",
      disclosure: "Your agent may send task details to its provider using your account.",
      apps: {
        mail: {
          name: "Mail",
          say: "I’ll sign it tomorrow.",
          field: "Reply",
          ask: "Draft a reply to Sam’s invitation.",
          result: "Reply drafted",
        },
        messages: {
          name: "Messages",
          say: "I’m running ten minutes late.",
          field: "Draft",
          ask: "Tell Maya how many signed up.",
          result: "Draft ready",
        },
        calendar: {
          name: "Calendar",
          say: "Friday design review",
          field: "Event title",
          ask: "Add dinner on Friday at seven.",
          result: "Dinner added",
        },
        reminders: {
          name: "Reminders",
          say: "Call the dentist",
          field: "Reminder title",
          ask: "Remind me to call the dentist at noon.",
          result: "Set for noon",
        },
        notes: {
          name: "Notes",
          say: "Oat milk and coffee",
          field: "Shopping list",
          ask: "Turn these notes into a checklist.",
          result: "Checklist ready",
        },
        safari: {
          name: "Safari",
          say: "Weekend train times",
          field: "Search field",
          ask: "Find a Saturday train to Boston.",
          result: "Trains listed",
        },
        finder: {
          name: "Finder",
          say: "Contract",
          field: "Search field",
          ask: "Find the latest contract.",
          result: "Contract found",
        },
        video: {
          name: "Video Editor",
          say: "Sea to Sky",
          field: "Project title",
          ask: "Cut the city shot and play it back.",
          result: "4-second preview",
        },
        any: {
          name: "Other apps",
          say: "See you after lunch.",
          field: "Text field",
          ask: "Summarize this window.",
          result: "Summary ready",
        },
      },
    },
  },
  zh: {
    nav: NAV_COPY.zh,
    sub: (key) => (
      <>
        按一下 {key} 离线听写，<span>连按两下让语音助手执行任务。</span>
      </>
    ),
    demoDescription:
      "动画模拟语音助手给 Priya 发消息并把会议添加到日历、听写邮件回复，以及让语音助手剪掉视频中的城市镜头并回放成片。",
    stillDescription: "听写的邮件回复写着，合同没问题，明天早上签字。",
    listening: "正在听写…",
    get: {
      button: "下载 Mac 版",
      free: "免费",
      assistant: "语音助手",
      agentHint: "语音助手需要在 Mac 上安装 Codex 或 Claude Code。",
      safe: "离线听写",
      needs: "macOS 15+",
      chip: "Apple 芯片",
    },
    lessons: {
      type: {
        step: "语音输入",
        title: "按一下，开口说",
        text: "再按一次结束。也可以按住说话，松开结束。",
      },
      task: {
        step: "语音助手演示",
        title: "汇总数据，起草回复",
        text: "连按两下右侧 Option 键，说「统计本周报名人数，帮我回复 Maya」。语音助手会算出总数，写好草稿。",
      },
      page: {
        step: "语音助手演示",
        title: "回复邀请，安排日程",
        text: "让语音助手根据当前邮件拟好回复，确认发送后，把晚餐时间和地点加入日历。",
      },
    },
    hint: { once: "按一下", onceThen: "开始，再按一下结束" },
    perks: {
      free: "免费",
      fast: "离线听写",
      lock: "本地语音模型",
      assistant: "语音助手",
      total: "汇总数据",
      reply: "起草回复",
      read: "读取邀请",
      confirm: "发送前确认",
      calendar: "添加日程",
    },
    reach: {
      title: "在常用应用里开口说",
      line: "把光标放进输入框，说出想写的内容。",
      taskLine: "选一个应用，看看语音助手可以帮你做什么。",
      disclosure: "它们可能会通过你的账号将任务内容发送给服务商。",
      apps: {
        mail: {
          name: "邮件",
          say: "我明天签字。",
          field: "回复正文",
          ask: "帮我回复 Sam 的晚餐邀请",
          result: "已起草回复",
        },
        messages: {
          name: "信息",
          say: "我会晚到十分钟。",
          field: "消息草稿",
          ask: "告诉 Maya 这周有多少人报名",
          result: "草稿已就绪",
        },
        calendar: {
          name: "日历",
          say: "周五设计评审",
          field: "日程标题",
          ask: "把周五晚上七点的聚餐加到日历",
          result: "已添加聚餐",
        },
        reminders: {
          name: "提醒事项",
          say: "给牙医打电话",
          field: "提醒标题",
          ask: "中午提醒我给牙医打电话",
          result: "已设为中午提醒",
        },
        notes: {
          name: "备忘录",
          say: "燕麦奶和咖啡",
          field: "购物清单",
          ask: "把这段笔记整理成待办清单",
          result: "已生成清单",
        },
        safari: {
          name: "Safari",
          say: "周末列车时刻表",
          field: "搜索框",
          ask: "查一下周六去波士顿的火车",
          result: "已列出车次",
        },
        finder: {
          name: "访达",
          say: "合同",
          field: "搜索框",
          ask: "找出最新版合同",
          result: "已找到合同",
        },
        video: {
          name: "视频剪辑",
          say: "从海岸到云端",
          field: "项目名称",
          ask: "剪掉城市那一段，放给我看",
          result: "回放 4 秒成片",
        },
        any: {
          name: "其他应用",
          say: "午饭后见。",
          field: "文本框",
          ask: "总结一下当前窗口的内容",
          result: "已生成摘要",
        },
      },
    },
  },
  ja: {
    nav: NAV_COPY.ja,
    sub: (key) => (
      <>
        {key} を1回押すとオフライン音声入力、
        <span>2回で音声アシスタントに作業を依頼。</span>
      </>
    ),
    demoDescription:
      "音声アシスタントが Priya にメッセージを送り、カレンダーに会議を追加するデモです。次にメールの返信を音声入力し、最後に音声アシスタントが動画から街のシーンをカットして再生します。",
    stillDescription:
      "音声入力した返信メールに、契約書に問題はなく明日の朝に署名すると書かれています。",
    listening: "音声入力中…",
    get: {
      button: "Mac 版をダウンロード",
      free: "無料",
      assistant: "音声アシスタント",
      agentHint:
        "音声アシスタントには Mac にインストールした Codex または Claude Code が必要です。",
      safe: "オフライン音声入力",
      needs: "macOS 15+",
      chip: "Apple シリコン",
    },
    lessons: {
      type: {
        step: "音声入力",
        title: "キーを押して話す",
        text: "もう一度押すと終了。押したまま話して、離して終了することもできます。",
      },
      task: {
        step: "音声アシスタントのデモ",
        title: "音声で集計と返信を依頼",
        text: "右の Option キーを2回押して、今週の申込数を質問。音声アシスタントが表を集計し、マヤへの返信を下書きします。",
      },
      page: {
        step: "音声アシスタントのデモ",
        title: "返信して予定を追加",
        text: "音声アシスタントに招待メールへの返信と予定の追加を依頼。送信前に返信を確認します。",
      },
    },
    hint: { once: "一度押して開始", onceThen: "もう一度押して終了" },
    perks: {
      free: "無料",
      fast: "オフライン音声入力",
      lock: "ローカル音声モデル",
      assistant: "音声アシスタント",
      total: "データ集計",
      reply: "返信の下書き",
      read: "招待を確認",
      confirm: "送信前に確認",
      calendar: "予定を追加",
    },
    reach: {
      title: "いつものアプリを声で操作",
      line: "入力欄にカーソルを置いて、書きたいことを話してください。",
      taskLine: "アプリを選ぶと、音声アシスタントに頼めることがわかります。",
      disclosure: "エージェントはご自身のアカウントでタスクの内容を提供元に送る場合があります。",
      apps: {
        mail: {
          name: "メール",
          say: "明日署名します。",
          field: "返信の本文",
          ask: "サムの招待に返信文を作って",
          result: "返信の下書き",
        },
        messages: {
          name: "メッセージ",
          say: "10分ほど遅れます。",
          field: "下書き",
          ask: "今週の申込数をマヤに伝えて",
          result: "下書きが完成",
        },
        calendar: {
          name: "カレンダー",
          say: "金曜日のデザインレビュー",
          field: "予定のタイトル",
          ask: "金曜夜7時の夕食を予定に入れて",
          result: "予定を追加",
        },
        reminders: {
          name: "リマインダー",
          say: "歯医者に電話する",
          field: "タイトル",
          ask: "正午に歯医者への電話を通知して",
          result: "正午に設定",
        },
        notes: {
          name: "メモ",
          say: "オーツミルクとコーヒー",
          field: "買い物リスト",
          ask: "このメモをチェックリストにして",
          result: "リストを作成",
        },
        safari: {
          name: "Safari",
          say: "週末の時刻表",
          field: "検索欄",
          ask: "土曜のボストン行きの列車を探して",
          result: "候補を表示",
        },
        finder: {
          name: "Finder",
          say: "契約書",
          field: "検索欄",
          ask: "最新の契約書を探して",
          result: "契約書を表示",
        },
        video: {
          name: "動画編集",
          say: "海から空へ",
          field: "プロジェクト名",
          ask: "街のシーンをカットして再生して",
          result: "4秒の動画を再生",
        },
        any: {
          name: "ほかのアプリ",
          say: "お昼のあとに会いましょう。",
          field: "入力欄",
          ask: "このウィンドウを要約して",
          result: "要約を作成",
        },
      },
    },
  },
};
/** "How it works", pressed on the homepage itself: the page scrolls to the first lesson. */
const goHow = (event: { preventDefault: () => void }) => {
  event.preventDefault();
  window.history.replaceState(null, "", "#how");
  window.dispatchEvent(new Event("vh-how"));
};
const LangContext = createContext<Lang>("en");
const useCopy = () => COPY[useContext(LangContext)];

/** The site's bar stays at the top of the window; the screen grows to fill what is below it. */
const NAV_H = 58;

export function OpenHootHero({ fontClass = "" }: { fontClass?: string }) {
  const deskRef = useRef<HTMLDivElement>(null);
  const offscreenRef = useRef(false);
  const skipRef = useRef(false);
  const barRef = useRef<HTMLDivElement>(null);
  const flowPathRef = useRef<SVGPathElement>(null);
  const flowTextRef = useRef<SVGTextPathElement>(null);
  const takeRef = useRef(0);
  const [lang, chooseLang] = useSiteLang();
  const copy = COPY[lang];
  const audioRef = useRef<AudioContext | null>(null);
  const soundRef = useRef(true);

  const [intro, setIntro] = useState<Intro>("boot");
  const [stillFrame, setStillFrame] = useState(false);
  const [bar, setBar] = useState<Bar>("hide");
  const [mode, setMode] = useState<Mode>("type");
  const [win, setWin] = useState<Win | null>(null);
  const [app, setApp] = useState("Finder");
  const [island, setIsland] = useState<Island>(IDLE);
  const [said, setSaid] = useState<{ id: number; words: Word[] }>({ id: 0, words: [] });
  const [out, setOut] = useState<Out | null>(null);
  const [lines, setLines] = useState<string[]>([]);
  const [typing, setTyping] = useState("");
  const [sent, setSent] = useState(false);
  const [delivered, setDelivered] = useState(false);
  const [eventOn, setEventOn] = useState(false);
  const [slot, setSlot] = useState(false);
  const [agent, setAgent] = useState({ on: false, tap: 0 });
  const agentRef = useRef<HTMLDivElement>(null);
  const arrowRef = useRef<HTMLSpanElement>(null);
  const swarmRef = useRef<HTMLDivElement>(null);
  const agentAt = useRef({ x: 630, y: 18 });
  const [edit, setEdit] = useState<EditPhase>("original");
  const editor = useRef<VideoPlayback>(null);
  const [scrolled, setScrolled] = useState(false);
  const [scene, setScene] = useState<Scene>("auto");
  /** True where the page simply scrolls: the lessons are then three cards in the page, not scenes in the screen. */
  const [flow, setFlow] = useState(false);
  useEffect(() => {
    // reduced motion counts too: with no growing screen, the lessons must still be shown somewhere
    const query = window.matchMedia(STILL_QUERY);
    const sync = () => setFlow(query.matches);
    sync();
    query.addEventListener("change", sync);
    return () => query.removeEventListener("change", sync);
  }, []);
  const sceneRef = useRef<Scene>("auto");

  // "How it works" leads to the first lesson: a place in the scroll scene, or the first card where the page
  // simply scrolls. Arriving from another page with #how lands there too.
  useEffect(() => {
    const go = (smooth: boolean) => {
      const behavior: ScrollBehavior = smooth ? "smooth" : "auto";
      const cards = document.querySelector<HTMLElement>(".vh-lessons");
      if (cards)
        window.scrollTo({
          top: cards.getBoundingClientRect().top + window.scrollY - NAV_H - 22,
          behavior,
        });
      else if (window.matchMedia("(prefers-reduced-motion: reduce)").matches)
        document.getElementById("apps")?.scrollIntoView();
      else window.scrollTo({ top: window.innerHeight * 1.25, behavior });
    };
    const onHow = () => go(true);
    window.addEventListener("vh-how", onHow);
    // after the first layout, so the cards (if any) are in the page
    const timer = window.location.hash === "#how" ? window.setTimeout(() => go(false), 120) : 0;
    return () => {
      window.removeEventListener("vh-how", onHow);
      window.clearTimeout(timer);
    };
  }, []);

  // Fit the 1280-wide drawing to the space it gets.
  // The nav capsule tightens once the page moves under it.
  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 16);
    onScroll();
    window.addEventListener("scroll", onScroll, { passive: true });
    return () => window.removeEventListener("scroll", onScroll);
  }, []);

  // The waveform rests as a row of dots that barely breathe. When speech reaches the bar it comes alive:
  // syllables swell and die away, the middle bars reaching furthest.
  const levelRef = useRef<number[]>([]);
  useEffect(() => {
    const bars = barRef.current?.querySelectorAll<HTMLElement>(".vh-wave i");
    const live = bar === "listen" || bar === "ready";
    if (!bars || !live || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const level = levelRef.current;
    const gain = bar === "listen" ? 1 : 0.13;
    let frame = 0;
    const tick = (now: number) => {
      const t = now / 1000;
      const syllable =
        0.25 + 0.75 * Math.pow(0.5 + 0.5 * Math.sin(t * 8.2) * Math.sin(t * 2.7 + 1), 1.4);
      bars.forEach((el, n) => {
        const reach = Number(el.style.getPropertyValue("--a")) || 1;
        const ripple = 0.5 + 0.5 * Math.sin(t * (9 + (n % 4) * 2.3) + n * 1.9);
        const target = reach * syllable * (0.3 + 0.7 * ripple) * gain;
        level[n] = (level[n] ?? 0) + (target - (level[n] ?? 0)) * 0.24;
        el.style.height = `${(3 + 19 * level[n]).toFixed(1)}px`;
      });
      frame = requestAnimationFrame(tick);
    };
    frame = requestAnimationFrame(tick);
    return () => {
      cancelAnimationFrame(frame);
      if (!live) levelRef.current = [];
    };
  }, [bar]);

  useEffect(() => {
    if (bar === "listen" || bar === "ready") return;
    levelRef.current = [];
    barRef.current
      ?.querySelectorAll<HTMLElement>(".vh-wave i")
      .forEach((el) => el.style.removeProperty("height"));
  }, [bar]);

  useEffect(() => {
    const desk = deskRef.current;
    if (!desk) return;
    const fit = () => {
      // phones crop the screen to its middle so it stays legible; a short, wide window shows all of it, smaller
      const floor = window.innerWidth <= 720 ? MIN_SCALE : 0.3;
      const scale = Math.max(desk.clientWidth / CANVAS_W, floor);
      desk.style.setProperty("--s", String(scale));
    };
    fit();
    const observer = new ResizeObserver(fit);
    observer.observe(desk);
    return () => observer.disconnect();
  }, []);

  // Scrolling does not move the page at first: the hero stays put and the screen grows until it fills the window,
  // so the visitor goes into the Mac instead of past it. Scrolling back shrinks it again.
  useEffect(() => {
    const desk = deskRef.current;
    const hero = desk?.closest<HTMLElement>(".vh-hero");
    const page = hero?.parentElement;
    if (!desk || !hero || !page) return;
    const still = window.matchMedia(STILL_QUERY);
    let frame = 0;
    const place = () => {
      frame = 0;
      const track = window.innerHeight * 1.1;
      const p = still.matches ? 0 : Math.min(Math.max(window.scrollY / track, 0), 1);
      const e = p < 0.5 ? 2 * p * p : 1 - (-2 * p + 2) ** 2 / 2;
      page.style.setProperty("--zoom", e.toFixed(4));
      // once inside, each further screen of scrolling is one gesture
      const depth = still.matches ? 0 : window.scrollY / window.innerHeight;
      const next: Scene =
        depth < 0.95
          ? "auto"
          : depth < 2.1
            ? "type"
            : depth < 3.25
              ? "task"
              : depth < 4.35
                ? "page"
                : "out";
      if (next !== sceneRef.current) {
        sceneRef.current = next;
        setScene(next);
      }
      if (e === 0) {
        desk.style.removeProperty("--h");
        desk.style.removeProperty("transform");
        desk.style.removeProperty("border-radius");
        return;
      }
      // where the screen rests inside the pinned hero, which is also where it sits in the window
      let left = 0;
      let top = 0;
      for (
        let node: HTMLElement | null = desk;
        node && node !== hero;
        node = node.offsetParent as HTMLElement | null
      ) {
        left += node.offsetLeft;
        top += node.offsetTop;
      }
      const scale = desk.offsetWidth / CANVAS_W;
      const bezel = 10 * scale;
      const wide = desk.offsetWidth - bezel * 2;
      // The screen always grows to the window's full width, so nothing on it is ever magnified past that.
      // Its height then follows the window: the desktop gets taller on a squarer window and shorter on a wide
      // one, the way a real display would, and what is pinned to its bottom edge (the voice bar) moves with it.
      const room = window.innerHeight - NAV_H;
      const full = window.innerWidth / wide;
      const k = 1 + (full - 1) * e;
      const x = (-left - bezel * full) * e;
      const y = (NAV_H - top - bezel * full) * e;
      const fitted = room / (full * scale);
      desk.style.setProperty("--h", (780 + (fitted - 780) * e).toFixed(1));
      // Leaving: the full screen steps back into a card around the middle of the window, and the rest of the
      // page comes up over it.
      const q = Math.min(Math.max((depth - 4.35) / 0.8, 0), 1);
      const away = q * q * (3 - 2 * q);
      const s = 1 - 0.14 * away;
      const cx = window.innerWidth / 2 - left;
      const cy = NAV_H + room / 2 - top;
      const tx = x * s + cx * (1 - s);
      const ty = y * s + cy * (1 - s);
      page.style.setProperty("--away", away.toFixed(4));
      desk.style.transform = `translate(${tx.toFixed(1)}px, ${ty.toFixed(1)}px) scale(${(k * s).toFixed(4)})`;
      desk.style.borderRadius = `${(28 * scale * (1 - e) + (26 * away) / (k * s)).toFixed(1)}px`;
    };
    const queue = () => {
      if (!frame) frame = requestAnimationFrame(place);
    };
    place();
    window.addEventListener("scroll", queue, { passive: true });
    window.addEventListener("resize", queue);
    return () => {
      cancelAnimationFrame(frame);
      window.removeEventListener("scroll", queue);
      window.removeEventListener("resize", queue);
    };
  }, []);

  // Stop the story while the desktop is scrolled out of view.
  useEffect(() => {
    const desk = deskRef.current;
    if (!desk) return;
    const observer = new IntersectionObserver(
      ([entry]) => {
        offscreenRef.current = !entry.isIntersecting;
      },
      { threshold: 0.15 },
    );
    observer.observe(desk);
    return () => observer.disconnect();
  }, []);

  useEffect(() => {
    const desk = deskRef.current;
    if (!desk) return;
    let dead = false;
    let frame = 0;
    /** The scene the running beat belongs to; when scroll picks another, the clocks below throw RESTART. */
    let playing: Scene = "auto";

    /** The first act plays quicker still than the rest: it is what a visitor waits through before anything lands. */
    let quick = 1;
    /** True during the opening, which always runs to its end: scrolled away mid-way, its key must not stay up. */
    let opening = false;

    /** Waits in story time: hidden and offscreen time does not count. */
    const wait = (ms: number, skippable = false) =>
      new Promise<void>((resolve, reject) => {
        let left = ms / (TEMPO * quick);
        let last = performance.now();
        const tick = (now: number) => {
          if (dead) return reject(STOP);
          if (sceneRef.current !== playing) return reject(RESTART);
          // the visitor has already scrolled on: the opening ends at once instead of playing over the page
          if (opening && window.scrollY > 40) return reject(RESTART);
          const dt = Math.min(now - last, 50);
          last = now;
          if (!offscreenRef.current || opening) left -= dt;
          if (left <= 0 || (skippable && skipRef.current)) resolve();
          else frame = requestAnimationFrame(tick);
        };
        frame = requestAnimationFrame(tick);
      });

    /** Like `wait`, and reports progress 0..1 on every frame. */
    const run = (ms: number, onFrame: (progress: number) => void) =>
      new Promise<void>((resolve, reject) => {
        let spent = 0;
        let last = performance.now();
        const tick = (now: number) => {
          if (dead) return reject(STOP);
          if (sceneRef.current !== playing) return reject(RESTART);
          const dt = Math.min(now - last, 50);
          last = now;
          if (!offscreenRef.current) spent += dt;
          onFrame(Math.min(spent / ms, 1));
          if (spent >= ms) resolve();
          else frame = requestAnimationFrame(tick);
        };
        frame = requestAnimationFrame(tick);
      });

    /** Short synthesized cues, on by default. A browser keeps a page silent until the visitor first clicks or
        presses a key, so they are heard from that moment on. */
    // Soft wooden notes around middle C, nothing bright: rising means "I'm listening", falling "got it", two
    // warm notes "done".
    const hz = (midi: number) => 440 * 2 ** ((midi - 69) / 12);
    let room: { context: AudioContext; input: GainNode } | undefined;
    /** A dry path plus two soft echoes, so the notes ring as they would in a room. */
    const hall = (audio: AudioContext) => {
      if (room?.context === audio) return room.input;
      const input = audio.createGain();
      input.connect(audio.destination);
      [0.19, 0.31].forEach((seconds, n) => {
        const delay = audio.createDelay(1);
        const back = audio.createGain();
        const dull = audio.createBiquadFilter();
        delay.delayTime.value = seconds;
        back.gain.value = n ? 0.05 : 0.09;
        dull.type = "lowpass";
        dull.frequency.value = 1400;
        input.connect(delay);
        delay.connect(dull).connect(back).connect(delay);
        back.connect(audio.destination);
      });
      room = { context: audio, input };
      return input;
    };
    const cue = (name: Cue, delay = 0, _pitch = 1, anywhere = false) => {
      const audio = audioRef.current;
      // only while the demo is the thing on screen; the key at the foot of the page asks for its own
      if (!audio || !soundRef.current || document.hidden) return;
      if (!anywhere && window.scrollY > window.innerHeight * 0.7) return;
      const out = hall(audio);
      /** One soft wooden note, like a small marimba bar: a round fundamental, a brief knock of overtone at the
          start, everything above it filtered away. */
      const ping = (from: number, to = from, at = 0, length = 0.4, level = 0.06) => {
        const t = audio.currentTime + delay + at;
        const gain = audio.createGain();
        const soft = audio.createBiquadFilter();
        soft.type = "lowpass";
        soft.frequency.value = 1700;
        soft.Q.value = 0.3;
        gain.gain.setValueAtTime(0.0001, t);
        gain.gain.exponentialRampToValueAtTime(level, t + 0.016);
        gain.gain.exponentialRampToValueAtTime(level * 0.3, t + length * 0.35);
        gain.gain.exponentialRampToValueAtTime(0.0001, t + length);
        [
          [1, 1, 1],
          [4, 0.07, 0.14],
        ].forEach(([ratio, share, life]) => {
          const osc = audio.createOscillator();
          const part = audio.createGain();
          osc.type = "sine";
          osc.frequency.setValueAtTime(hz(from) * ratio, t);
          if (to !== from) osc.frequency.exponentialRampToValueAtTime(hz(to) * ratio, t + 0.12);
          part.gain.setValueAtTime(share, t);
          part.gain.exponentialRampToValueAtTime(0.0001, t + length * life);
          osc.connect(part).connect(gain);
          osc.start(t);
          osc.stop(t + length + 0.05);
        });
        gain.connect(soft).connect(out);
      };
      // Few sounds, each a moment: called, heard, sent, done. All sit around middle C, nothing bright.
      // called: two notes stepping up; a task steps up once more
      if (name === "start" || name === "task") {
        ping(62, 62, 0, 0.3);
        ping(67, 67, 0.1, 0.45);
        if (name === "task") ping(71, 71, 0.2, 0.5, 0.05);
      }
      // heard: the same two notes stepping back down
      if (name === "stop") {
        ping(67, 67, 0, 0.28, 0.05);
        ping(62, 62, 0.1, 0.45, 0.05);
      }
      // sent: one note that slides up a little
      if (name === "send") ping(64, 69, 0, 0.36, 0.05);
      // done: two warm notes, the upper one left to ring
      if (name === "done") {
        ping(67, 67, 0, 0.45, 0.055);
        ping(74, 74, 0.11, 0.8, 0.05);
      }
      // the opening: the key goes down and the capsule comes up, three notes climbing
      if (name === "intro") {
        ping(57, 57, 0, 0.45, 0.055);
        ping(64, 64, 0.16, 0.55, 0.05);
        ping(69, 69, 0.32, 0.9, 0.045);
      }
      // words, typing and windows are silent
    };

    // the closing key is outside this component; it asks for the same two cues by event
    const onCue = (event: Event) => {
      const name = (event as CustomEvent<Cue>).detail;
      if (name === "start" || name === "done") cue(name, 0, 1, true);
    };
    window.addEventListener("vh-cue", onCue);

    const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (reduced) {
      // One still frame: the desktop open, the first sentence already typed.
      setStillFrame(true);
      setIntro("done");
      setWin("mail");
      setApp("Mail");
      setLines([MAIL_TAKE.typed]);
      return () => window.removeEventListener("vh-cue", onCue);
    }

    const onKey = (event: KeyboardEvent) => {
      if (event.code === "AltRight") skipRef.current = true;
    };
    window.addEventListener("keydown", onKey);

    const open = (next: Win) => {
      setWin(next);
      setApp(APP_NAME[next]);
      cue("open");
    };
    const close = async () => {
      setWin(null);
      cue("close");
      await wait(420);
    };

    /** What is said arrives from the left: the whole rough sentence, fillers and all, snakes along a curve
        into the voice bar and is swallowed there. */
    const speak = async (take: Take, as: Mode) => {
      setMode(as);
      setSaid({ id: ++takeRef.current, words: take.said });
      setBar("ready");
      cue(as === "task" ? "task" : "start");
      await wait(60); // let the new sentence render before measuring it
      const path = flowPathRef.current;
      const text = flowTextRef.current;
      if (!path || !text) return;
      const total = path.getTotalLength();
      const length = text.getComputedTextLength();
      const travel = total + length;
      // a drop for each word as it reaches the bar; the sentence goes in tail first
      const letters = take.said.reduce((sum, word) => sum + word.text.length + 1, 0);
      let behind = 0;
      [...take.said].reverse().forEach((word, n) => {
        const at = (total + (behind / letters) * length) / FLOW_SPEED;
        behind += word.text.length + 1;
        cue(word.filler ? "filler" : "word", at / 1000, 0.86 + ((n * 7) % 5) * 0.07);
      });
      text.setAttribute("startOffset", String(-length));
      // The moment the sentence touches the bar, the clean line starts leaving the other side, at the same pace:
      // one ribbon goes in rough and comes out finished.
      const clean = (take.clean ?? take.typed).split(" ");
      let writing = false;
      const speed = FLOW_SPEED * (quick > 1 ? 1.18 : 1);
      await run(travel / speed, (progress) => {
        text.setAttribute("startOffset", String(-length + travel * progress));
        if (!writing && progress >= (total - 30) / travel) {
          writing = true;
          setBar("listen");
          setOut({
            id: takeRef.current,
            words: clean,
            ms: Math.round((length + 30) / FLOW_SPEED),
            gone: false,
          });
          cue("out");
        }
      });
    };

    /** Done is pressed: the finished line is handed to whatever takes it, and the bar leaves. */
    const hand = async () => {
      setBar("think");
      cue("stop");
      await wait(460);
      setOut((current) => current && { ...current, gone: true });
      setBar("hide");
    };

    /** Dictation: one tap, talk, tap again; the clean sentence streams to `onText`. */
    const dictate = async (take: Take, onText: (text: string) => void) => {
      await speak(take, "type");
      await hand();
      await wait(120);
      // OpenHoot inserts finished text; a fast stream reads better than a single jump.
      let typed = "";
      for (const part of take.typed.split(/(?<= )/)) {
        typed += part;
        onText(typed);
        cue("key", 0, 0.9 + (typed.length % 4) * 0.06);
        await wait(24);
      }
    };

    /** Scripted task scene in the homepage animation. */
    const command = async (take: Take, working: Island) => {
      await speak(take, "task");
      await hand();
      await wait(200);
      setIsland(working);
      await wait(520);
    };

    /** OpenHoot’s own pointer: it leaves the island, goes to where the work lands, presses, and goes home.
        A picture of the agent acting, placed by measuring the real element so it survives layout changes. */
    const HOME = { x: 630, y: 18 };
    let side = 1;
    /** One flight: an arc, never a straight line. The arrow leans into the turn and straightens as it lands,
        and it comes in a little hot, so it has to settle. */
    const fly = async (to: { x: number; y: number }) => {
      const from = { ...agentAt.current };
      const dx = to.x - from.x;
      const dy = to.y - from.y;
      const far = Math.hypot(dx, dy);
      if (far < 2) return;
      side = -side;
      // the arc bows to one side, then the other on the next flight
      const bow = Math.min(far * 0.28, 150) * side;
      const cx = from.x + dx / 2 + (-dy / far) * bow;
      const cy = from.y + dy / 2 + (dx / far) * bow;
      await run(Math.min(520 + far * 1.1, 1250) / (1.2 * quick), (p) => {
        // slow start, quick middle, a long glide in
        const e = p < 0.5 ? 4 * p * p * p : 1 - (-2 * p + 2) ** 3 / 2;
        const u = 1 - e;
        const x = u * u * from.x + 2 * u * e * cx + e * e * to.x;
        const y = u * u * from.y + 2 * u * e * cy + e * e * to.y;
        const hx = 2 * u * (cx - from.x) + 2 * e * (to.x - cx);
        const hy = 2 * u * (cy - from.y) + 2 * e * (to.y - cy);
        // the arrow's tip rests pointing up and to the left; turn it toward where it is going while it moves
        let turn = (Math.atan2(hy, hx) * 180) / Math.PI + 135;
        turn = ((turn + 540) % 360) - 180;
        const lean = turn * Math.sin(Math.PI * p) ** 0.7;
        agentAt.current = { x, y };
        if (agentRef.current)
          agentRef.current.style.translate = `${x.toFixed(1)}px ${y.toFixed(1)}px`;
        if (arrowRef.current) arrowRef.current.style.rotate = `${lean.toFixed(1)}deg`;
      });
    };
    const reach = async (selector: string, fx = 0.5, fy = 0.5) => {
      const screen = desk.querySelector(".vh-screen");
      const target = desk.querySelector(selector);
      if (!screen || !target) return;
      const frame = screen.getBoundingClientRect();
      const box = target.getBoundingClientRect();
      const scale = frame.width / 1260;
      setAgent((now) => ({ ...now, on: true }));
      await fly({
        x: (box.left + box.width * fx - frame.left) / scale,
        y: (box.top + box.height * fy - frame.top) / scale,
      });
      await wait(160);
    };
    const press = async () => {
      setAgent((now) => ({ ...now, tap: now.tap + 1 }));
      cue("key", 0, 0.8);
      await wait(220);
    };
    const home = async () => {
      await fly(HOME);
      setAgent((now) => ({ ...now, on: false }));
      await wait(300);
    };

    /** Clears the desktop between scenes: no window, no island, no bar, nothing half-typed. */
    const reset = (keepBar = false) => {
      setWin(null);
      setIsland(IDLE);
      // straight after the opening the capsule is already up: it stays, and the first sentence comes to it
      if (!keepBar) setBar("hide");
      setOut(null);
      setSaid({ id: ++takeRef.current, words: [] });
      setLines([]);
      setTyping("");
      setSent(false);
      setDelivered(false);
      setEventOn(false);
      setSlot(false);
      setEdit("original");
      setAgent((now) => ({ ...now, on: false }));
      agentAt.current = { ...HOME };
      if (agentRef.current) agentRef.current.style.translate = `${HOME.x}px ${HOME.y}px`;
      flowTextRef.current?.setAttribute("startOffset", "-9999");
    };

    const duoBeat = async () => {
      // 2. The hook: one sentence, two apps. The desktop is empty while it is said; only once the island has
      //    taken the task do the two apps it needs come out of it, and the work is done in them.
      quick = 1.3;
      await command(DUO_TAKE, { state: "work", app: "OpenHoot", text: "On it" });
      open("duo");
      await wait(1100);
      // OpenHoot asks before it sends: the message is shown under the island, and its pointer presses Send
      setIsland({ state: "work", app: "Messages", text: "Confirm" });
      await wait(450);
      setIsland({ state: "work", app: "Messages", text: "Confirm", result: DUO_CONFIRM });
      await wait(700);
      await reach(".vh-isl-go");
      await wait(260);
      await press();
      setIsland({ state: "work", app: "Messages", text: "Sending to Priya" });
      await wait(420);
      setSent(true);
      cue("send");
      await wait(520);
      setDelivered(true);
      await wait(260);
      // then across to the week: the hour is marked out first, and the press fills it in
      setIsland({ state: "work", app: "Calendar", text: "Adding event" });
      await reach(".vh-event.is-new", 0.5, 0.5);
      setSlot(true);
      await wait(380);
      await press();
      setEventOn(true);
      await wait(600);
      await home();
      setIsland({ state: "done", app: "OpenHoot", text: "2 things done" });
      cue("done");
      await wait(450);
      // the island opens downward to show what was done
      setIsland({ state: "done", app: "OpenHoot", text: "2 things done", result: DUO_RESULT });
      await wait(3000);
      setIsland({ state: "done", app: "OpenHoot", text: "2 things done" });
      await wait(420);
      setIsland(IDLE);
      await close();
      quick = 1;
      setSent(false);
      setDelivered(false);
      setEventOn(false);
      setSlot(false);
    };
    const mailBeat = async () => {
      // 3. Dictation where it is used most: Jonah is waiting on an answer, and the reply is spoken.
      open("mail");
      await wait(650);
      await dictate(MAIL_TAKE, setTyping);
      setLines([MAIL_TAKE.typed]);
      setTyping("");
      await wait(1300);
      await close();
      setLines([]);
    };
    const videoBeat = async () => {
      const app = APP_NAME.video;
      open("video");
      await wait(720);
      await command(VIDEO_TAKE, { state: "work", app, text: "Finding city shot" });
      await reach('.vh-editor-clip[data-clip="city"]');
      await press();
      setEdit("selected");
      setIsland({ state: "work", app, text: "Removing clip" });
      await wait(680);
      await reach(".vh-editor-delete");
      await press();
      setEdit("cut");
      await wait(950);
      setIsland({ state: "work", app, text: "Preview" });
      await reach(".vh-editor-play");
      await press();
      setAgent((now) => ({ ...now, on: false }));
      editor.current?.seek(0);
      setEdit("playing");
      await run(4000, (progress) => editor.current?.seek(progress));
      setEdit("done");
      cue("done");
      setIsland({ state: "done", app, text: "Edit ready", result: VIDEO_RESULT });
      await wait(3100);
      setIsland(IDLE);
      await close();
      setApp("Finder");
      reset();
      await wait(300);
    };

    const story = async () => {
      // true for the one pass that follows the opening, where the capsule is carried over
      let opened = false;
      // 1. One key on a dark page. It is pressed, a capsule pops out of it, and the screen opens from the capsule.
      if (window.scrollY > 40) {
        setIntro("done");
      } else {
        try {
          const wrap = desk.parentElement;
          const rect = desk.getBoundingClientRect();
          const floor = window.innerWidth <= 720 ? MIN_SCALE : 0.3;
          const scale = Math.max(desk.clientWidth / CANVAS_W, floor);
          const barY = rect.top + rect.height * 0.92;
          // line the real voice bar up with the capsule in the middle of the page, at the same size
          wrap?.style.setProperty("--iy", `${Math.round(window.innerHeight * 0.44 - barY)}px`);
          wrap?.style.setProperty("--is", String(150 / (164 * scale)));
          opening = true;
          setIntro("key");
          await wait(400 * TEMPO, true);
          setIntro("press");
          // heard wherever the browser lets a page sound before a click; elsewhere the first cue after one
          cue("intro");
          await wait(150 * TEMPO);
          setBar("listen");
          setIntro("capsule");
          await wait(450 * TEMPO);
          setIntro("open");
          await wait(760 * TEMPO);
          setIntro("done");
          opened = true;
        } catch (reason) {
          // scrolled into the screen before the opening finished: skip to the end of it
          if (reason !== RESTART) throw reason;
          setIntro("done");
        }
        opening = false;
      }

      // The loop above the fold plays every beat; inside the screen, scroll position picks one gesture and it repeats.
      for (;;) {
        playing = sceneRef.current;
        quick = 1;
        reset(opened && playing === "auto");
        opened = false;
        try {
          await wait(playing === "auto" ? 0 : 500);
          for (;;) {
            if (playing !== "auto") {
              // inside the screen the desktop is only a backdrop: the lesson in front of it does the showing
              setApp("Finder");
              await wait(3600000);
            } else {
              await duoBeat();
              await mailBeat();
              await videoBeat();
            }
            await wait(playing === "auto" ? 0 : 900);
          }
        } catch (reason) {
          if (reason !== RESTART) throw reason;
        }
      }
    };

    story().catch((reason) => {
      if (reason !== STOP) throw reason;
    });
    return () => {
      dead = true;
      cancelAnimationFrame(frame);
      window.removeEventListener("keydown", onKey);
      window.removeEventListener("vh-cue", onCue);
    };
  }, []);

  // The trailing lights: a spring chain behind the pointer, each one also circling on its own.
  useEffect(() => {
    if (!agent.on) return;
    const dots = Array.from(swarmRef.current?.children ?? []) as HTMLElement[];
    const at = dots.map(() => ({ ...agentAt.current }));
    let frame = 0;
    const tick = (now: number) => {
      let lead = agentAt.current;
      at.forEach((dot, n) => {
        const orbit = 7 + n * 2.5;
        const turn = now / (260 + n * 70) + n * 1.9;
        const goal = {
          x: lead.x + 14 + Math.cos(turn) * orbit,
          y: lead.y + 16 + Math.sin(turn * 1.3) * orbit,
        };
        const pull = 0.2 - n * 0.028;
        dot.x += (goal.x - dot.x) * pull;
        dot.y += (goal.y - dot.y) * pull;
        dots[n].style.translate = `${dot.x.toFixed(1)}px ${dot.y.toFixed(1)}px`;
        lead = dot;
      });
      frame = requestAnimationFrame(tick);
    };
    frame = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(frame);
  }, [agent.on]);

  // Sound needs no switch: it starts at the visitor's first click or key press, the earliest a browser allows.
  useEffect(() => {
    const wake = () => {
      if (!audioRef.current && window.AudioContext) audioRef.current = new window.AudioContext();
      void audioRef.current?.resume().catch(() => undefined);
    };
    // try at once, for the opening: a browser that already trusts the site with sound will play it
    wake();
    window.addEventListener("pointerdown", wake);
    window.addEventListener("keydown", wake);
    return () => {
      window.removeEventListener("pointerdown", wake);
      window.removeEventListener("keydown", wake);
      void audioRef.current?.close().catch(() => undefined);
      audioRef.current = null;
    };
  }, []);

  return (
    <LangContext.Provider value={lang}>
      <div className={`vh ${fontClass}`.trim()} data-intro={intro} data-lang={lang}>
        <PageGrain />
        {/* whose page this is, over the key for as long as the key is up; it adds no time to the opening */}
        <div className="vh-brandmark" aria-hidden="true">
          <OpenHootIcon size={38} />
          <span className="vh-wordmark">
            OpenHoot
            <i />
          </span>
        </div>
        <div className="vh-key" aria-hidden="true">
          <i className="vh-key-ring" />
          {/* the neighbours on the bottom row, out of focus: enough to say "keyboard" */}
          <div className="vh-ghost is-l">
            <b>⌘</b>
            <span>command</span>
          </div>
          <div className="vh-ghost is-r">
            <b>◀</b>
          </div>
          <div className="vh-keycap">
            <b>⌥</b>
            <span>option</span>
            {/* the same capsule as the voice bar on the desktop, so the hand-off between the two cannot be seen */}
            <em>
              <span className="vh-bar-x">
                <svg viewBox="0 0 16 16">
                  <path d="m4.4 4.4 7.2 7.2m0-7.2-7.2 7.2" />
                </svg>
              </span>
              <span className="vh-wave">
                {Array.from({ length: BARS }, (_, n) => (
                  <i key={n} style={barStyle(n)} />
                ))}
              </span>
              <span className="vh-bar-ok">
                <svg viewBox="0 0 16 16">
                  <path d="m3.6 8.5 3 3 5.8-6.6" />
                </svg>
              </span>
            </em>
          </div>
        </div>

        <SiteNav lang={lang} onLang={chooseLang} scrolled={scrolled} how="#how" onHow={goHow} />

        <main className="vh-hero">
          <div className="vh-copy">
            <h1 className="vh-h1" lang="en">
              {headline[0]} <span>{headline[1]}</span>
            </h1>
            <p className="vh-sub">
              {copy.sub(<kbd>{lang === "en" ? "right ⌥" : lang === "zh" ? "右侧 ⌥" : "右 ⌥"}</kbd>)}
            </p>
            <Download glass />
          </div>

          <div className="vh-deskwrap" id="demo">
            <div
              className="vh-desk"
              ref={deskRef}
              role="img"
              aria-label={stillFrame ? copy.stillDescription : copy.demoDescription}
            >
              <div className="vh-canvas" aria-hidden="true">
                <div
                  className="vh-screen"
                  data-duo={win === "duo" || undefined}
                  data-driven={island.state === "work" || undefined}
                >
                  <div className="vh-wall">
                    <LiveWall />
                  </div>
                  {/* while OpenHoot is working the Mac, a soft light sits on the edge of the screen */}
                  <i className="vh-takeover" />

                  <div className="vh-menubar">
                    <div className="vh-menu-l">
                      <AppleGlyph />
                      <b>{app}</b>
                      {(win === "video" || win === "duo") && <span>{copy.lessons.task.step}</span>}
                    </div>
                    <div className="vh-menu-r">
                      <OpenHootIcon size={20} />
                      <span>9:41</span>
                    </div>
                  </div>

                  <div
                    className="vh-island"
                    data-state={island.state}
                    data-result={
                      island.result ? (island.result.tone === "map" ? "tall" : "") : undefined
                    }
                  >
                    <div className="vh-isl-in">
                      <div className="vh-isl-row">
                        <div className="vh-isl-l">
                          <span className="vh-isl-bars">
                            <i />
                            <i />
                            <i />
                          </span>
                          {island.app}
                        </div>
                        <div className="vh-isl-r">
                          {island.text}
                          <svg className="vh-ring" viewBox="0 0 20 20">
                            <circle className="vh-ring-track" cx="10" cy="10" r="7.5" />
                            <circle className="vh-ring-arc" cx="10" cy="10" r="7.5" />
                            <path className="vh-ring-check" d="m6.6 10.3 2.3 2.3 4.5-4.9" />
                          </svg>
                        </div>
                      </div>
                      <ResultCard result={island.result} />
                    </div>
                  </div>

                  {/* Mail: a message that wants an answer, and the reply being spoken into it */}
                  <div className="vh-win vh-notes vh-mail" data-open={win === "mail" || undefined}>
                    <aside className="vh-notes-side">
                      <div className="vh-lights">
                        <i />
                        <i />
                        <i />
                      </div>
                      <div className="vh-notes-search">
                        <svg viewBox="0 0 16 16" aria-hidden="true">
                          <circle cx="7" cy="7" r="4.2" />
                          <path d="m10.2 10.2 3 3" />
                        </svg>
                        Search
                      </div>
                      <p className="vh-notes-group">Inbox</p>
                      <div className="vh-note is-on">
                        <b>Jonah Reyes</b>
                        <span>
                          <em>9:12 AM</em> Contract v3, ready to sign?
                        </span>
                      </div>
                      <div className="vh-note">
                        <b>Priya Shah</b>
                        <span>
                          <em>8:40 AM</em> Notes from the design review
                        </span>
                      </div>
                      <div className="vh-note">
                        <b>Maya Chen</b>
                        <span>
                          <em>Yesterday</em> Onboarding copy, second pass
                        </span>
                      </div>
                      <div className="vh-note">
                        <b>Mia Lee</b>
                        <span>
                          <em>Yesterday</em> Footage for Sea to Sky
                        </span>
                      </div>
                    </aside>
                    <section className="vh-notes-main">
                      <div className="vh-toolbar">
                        <ToolbarGlyphs />
                      </div>
                      <div className="vh-mail-body">
                        <h2>Contract v3, ready to sign?</h2>
                        <div className="vh-mail-from">
                          <i>JR</i>
                          <p>
                            <b>Jonah Reyes</b>
                            <span>To: me · 9:12 AM</span>
                          </p>
                        </div>
                        <p>
                          Attached is the final version with the two changes we talked about. Can
                          you confirm before Friday?
                        </p>
                        <span className="vh-mail-file">
                          <svg viewBox="0 0 16 16" aria-hidden="true">
                            <path d="M4 1.8h5.2L12.5 5v8.2a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V2.8a1 1 0 0 1 1-1Zm5 .2V5h3" />
                          </svg>
                          Contract-v3.pdf <em>184 KB</em>
                        </span>
                        <div className="vh-reply">
                          <p className="vh-reply-to">
                            <svg viewBox="0 0 16 16" aria-hidden="true">
                              <path d="M6.5 4 2.8 7.7l3.7 3.7M3 7.7h6.200a3.800 3.800 0 0 1 3.800 3.800v.5" />
                            </svg>
                            Jonah Reyes
                          </p>
                          <p className="vh-doc-live vh-reply-text">
                            {(lines[0] ?? typing).split(/(?<= )/).map((part, n) => (
                              <span key={n}>{part}</span>
                            ))}
                            <i className="vh-caret" />
                          </p>
                          <span
                            className="vh-reply-send"
                            data-ready={lines.length > 0 || undefined}
                          >
                            Send
                          </span>
                        </div>
                      </div>
                    </section>
                  </div>

                  {/* Calendar */}
                  <div
                    className="vh-win vh-calendar"
                    data-open={win === "calendar" || win === "duo" || undefined}
                  >
                    <div className="vh-cal-bar">
                      <div className="vh-lights">
                        <i />
                        <i />
                        <i />
                      </div>
                      <h2>
                        December <span>2026</span>
                      </h2>
                      <div className="vh-cal-nav">
                        <svg viewBox="0 0 16 16" aria-hidden="true">
                          <path d="m9.6 3.8-4 4.2 4 4.2" />
                        </svg>
                        <span>Today</span>
                        <svg viewBox="0 0 16 16" aria-hidden="true">
                          <path d="m6.4 3.8 4 4.2-4 4.2" />
                        </svg>
                      </div>
                      <div className="vh-seg">
                        <span>Day</span>
                        <span className="is-on">Week</span>
                        <span>Month</span>
                        <span>Year</span>
                      </div>
                    </div>
                    <div className="vh-cal-days">
                      {DAYS.map((day) => (
                        <span key={day}>
                          {day.split(" ")[0]} <b>{day.split(" ")[1]}</b>
                        </span>
                      ))}
                    </div>
                    <div className="vh-cal-allday">
                      <em>all-day</em>
                      <span>Release week</span>
                    </div>
                    <div className="vh-cal-grid">
                      {HOURS.map((hour, n) => (
                        <em key={hour} style={{ top: n * 60 }}>
                          {hour}
                        </em>
                      ))}
                      {EVENTS.map((event) => (
                        <div
                          key={event.title}
                          className={`vh-event is-${event.tone}`}
                          style={{
                            left: `calc(${event.day} * 100% / 7)`,
                            top: (event.start - 10) * 60,
                            height: event.hours * 60 - 3,
                          }}
                        >
                          <b>{event.title}</b>
                          {event.hours > 0.5 && <span>{event.time}</span>}
                        </div>
                      ))}
                      <i className="vh-slot" data-on={(slot && !eventOn) || undefined} />
                      <div
                        className="vh-event is-blue is-new"
                        data-on={eventOn || undefined}
                        style={{ left: "calc(4 * 100% / 7)", top: 240, height: 57 }}
                      >
                        <b>{EVENT_TITLE}</b>
                        <span>2 – 3 PM</span>
                      </div>
                    </div>
                  </div>

                  {/* Messages */}
                  <div
                    className="vh-win vh-messages"
                    data-open={win === "messages" || win === "duo" || undefined}
                  >
                    <aside className="vh-msg-side">
                      <div className="vh-lights">
                        <i />
                        <i />
                        <i />
                      </div>
                      <div className="vh-msg-search">
                        <svg viewBox="0 0 20 20" aria-hidden="true">
                          <circle cx="9" cy="9" r="5" />
                          <path d="m13 13 3.5 3.5" />
                        </svg>
                        Search
                      </div>
                      <div className="vh-chat is-on">
                        <i className="vh-av vh-av-p">PS</i>
                        <div>
                          <p>
                            <b>Priya Shah</b>
                            <em>9:38 AM</em>
                          </p>
                          <span>
                            {sent ? DUO_MESSAGE : "When is it? I need to block the time."}
                          </span>
                        </div>
                      </div>
                      <div className="vh-chat">
                        <i className="vh-av vh-av-j">JR</i>
                        <div>
                          <p>
                            <b>Jonah Reyes</b>
                            <em>9:12 AM</em>
                          </p>
                          <span>Staging stays frozen until the sync is fixed.</span>
                        </div>
                      </div>
                      <div className="vh-chat">
                        <i className="vh-av vh-av-m">MC</i>
                        <div>
                          <p>
                            <b>Maya Chen</b>
                            <em>Yesterday</em>
                          </p>
                          <span>Sent you the onboarding copy. Tear it apart.</span>
                        </div>
                      </div>
                      <div className="vh-chat">
                        <i className="vh-av vh-av-d">D</i>
                        <div>
                          <p>
                            <b>Design team</b>
                            <em>Tuesday</em>
                          </p>
                          <span>Leo: pushing the new icons tonight</span>
                        </div>
                      </div>
                    </aside>
                    <section className="vh-msg-main">
                      <div className="vh-msg-head">
                        <span>To:</span> Priya Shah
                        <svg viewBox="0 0 22 16" aria-hidden="true">
                          <rect x="1" y="2.5" width="13" height="11" rx="3" />
                          <path d="m14.5 6.6 5-2.6v8l-5-2.6" />
                        </svg>
                      </div>
                      <div className="vh-thread">
                        <p className="vh-thread-time">
                          <b>iMessage</b> Yesterday 6:02 PM
                        </p>
                        <p className="vh-bubble is-mine">
                          The launch deck is in the shared folder.
                        </p>
                        <p className="vh-bubble">Got it. Looks good to me 👍</p>
                        <p className="vh-thread-time">
                          <b>iMessage</b> Today 9:38 AM
                        </p>
                        <p className="vh-bubble">Are we still doing the design review this week?</p>
                        <p className="vh-bubble">When is it? I need to block the time.</p>
                        {sent && (
                          <>
                            <p className="vh-bubble is-mine">{DUO_MESSAGE}</p>
                            <p className="vh-delivered" data-on={delivered || undefined}>
                              Delivered
                            </p>
                          </>
                        )}
                      </div>
                      <div className="vh-compose">
                        <i className="vh-compose-plus" />
                        <div className="vh-field">
                          iMessage
                          <i className="vh-caret" />
                        </div>
                      </div>
                    </section>
                  </div>

                  <VideoEditor
                    ref={editor}
                    open={win === "video"}
                    phase={edit}
                    command={VIDEO_TAKE.typed}
                  />

                  <svg className="vh-said" viewBox="0 0 1260 780" aria-hidden="true">
                    <path id="vh-flow-path" ref={flowPathRef} d={FLOW_PATH} fill="none" />
                    <text dy="0.34em">
                      <textPath ref={flowTextRef} href="#vh-flow-path" startOffset="-9999">
                        {said.words.map((word, n) => (
                          <tspan
                            key={`${said.id}-${n}`}
                            className={word.filler ? "is-filler" : undefined}
                          >
                            {word.text}{" "}
                          </tspan>
                        ))}
                      </textPath>
                    </text>
                  </svg>

                  {/* the lights that trail OpenHoot’s pointer: each chases the one ahead, so the group swings wide on turns */}
                  <div className="vh-swarm" ref={swarmRef} data-on={agent.on || undefined}>
                    <i />
                    <i />
                    <i />
                    <i />
                    <i />
                  </div>
                  <div
                    className="vh-agent"
                    ref={agentRef}
                    data-on={agent.on || undefined}
                    style={{ translate: "630px 18px" }}
                  >
                    {agent.tap > 0 && <i key={agent.tap} className="vh-agent-ring" />}
                    <span className="vh-agent-in">
                      <span className="vh-agent-arrow" ref={arrowRef}>
                        <svg key={`p${agent.tap}`} viewBox="0 0 24 24" aria-hidden="true">
                          <path d="M5 3.2 19.4 11a1 1 0 0 1-.1 1.8l-5.6 2-2.4 5.5a1 1 0 0 1-1.9-.2Z" />
                        </svg>
                      </span>
                      <b>OpenHoot</b>
                    </span>
                  </div>

                  {out && (
                    <div
                      key={out.id}
                      className="vh-out"
                      data-mode={mode}
                      data-gone={out.gone || undefined}
                      aria-hidden="true"
                    >
                      <p
                        style={
                          {
                            "--ms": `${out.ms}ms`,
                            "--step": `${Math.round((out.ms * 0.9) / out.words.length)}ms`,
                          } as CSSProperties
                        }
                      >
                        {out.words.map((word, n) => (
                          <span key={n} style={{ "--n": n } as CSSProperties}>
                            {word}
                          </span>
                        ))}
                      </p>
                    </div>
                  )}

                  <div className="vh-bar" ref={barRef} data-state={bar} data-mode={mode}>
                    <span className="vh-bar-x">
                      <svg viewBox="0 0 16 16" aria-hidden="true">
                        <path d="m4.4 4.4 7.2 7.2m0-7.2-7.2 7.2" />
                      </svg>
                    </span>
                    <span className="vh-wave">
                      {Array.from({ length: BARS }, (_, n) => (
                        <i key={n} style={barStyle(n)} />
                      ))}
                    </span>
                    <span className="vh-bar-ok">
                      <svg viewBox="0 0 16 16" aria-hidden="true">
                        <path d="m3.6 8.5 3 3 5.8-6.6" />
                      </svg>
                    </span>
                  </div>
                </div>
              </div>
            </div>
          </div>
        </main>
        {/* Dictation instructions and two scripted examples. */}
        {flow ? (
          <div className="vh-lessons">
            <LessonCard kind="type" />
            <Perks on kind="type" />
            <LessonCard kind="task" />
            <Perks on kind="task" />
            <LessonCard kind="page" />
            <Perks on kind="page" />
          </div>
        ) : (
          <Lesson scene={scene} />
        )}
        {/* the distance scrolled while the screen grows, and a little more to rest in it */}
        <div className="vh-zoomtrack" aria-hidden="true" />
        {/* Out of the desktop: what it reaches, where your voice goes, and the way in */}
        <After />
      </div>
    </LangContext.Provider>
  );
}

/* The picture is 780 tall; a taller screen has plain blue below it. The same stray grain goes on there as a
   repeating tile, at the picture's own dot size, so the plate does not end on a line. */
function grainTile(wall: HTMLElement, from: number) {
  const tile = document.createElement("canvas");
  tile.width = 560;
  tile.height = 560;
  const ink = tile.getContext("2d");
  if (!ink) return;
  let seed = from;
  const dots = ink.createImageData(560, 560);
  for (let at = 0; at < dots.data.length; at += 4) {
    seed = (seed * 1664525 + 1013904223) >>> 0;
    dots.data[at] = 255;
    dots.data[at + 1] = 255;
    dots.data[at + 2] = 255;
    dots.data[at + 3] = seed / 4294967296 < 0.012 ? 238 : 0;
  }
  ink.putImageData(dots, 0, 0);
  wall.style.setProperty("--vh-grain-tile", `url(${tile.toDataURL()})`);
}

const WALL_VERTEX = `attribute vec2 at; void main() { gl_Position = vec4(at, 0.0, 1.0); }`;
/* Each pixel is a dot or nothing: it is lit when the picture there is lighter than that pixel's own fixed random
   number. So anything that changes the picture under the dots (the camera, a passing light) or slides the random
   numbers makes the dots themselves move, the way sand does. `depth` is how many screens the visitor has scrolled. */
const WALL_FRAGMENT = `precision highp float;
uniform sampler2D picture; uniform sampler2D dice; uniform vec2 size; uniform float fit; uniform float depth;
void main() {
  vec2 uv = vec2(gl_FragCoord.x / size.x, 1.0 - gl_FragCoord.y / size.y);
  float inside = smoothstep(0.0, 1.0, depth);
  float side = abs(uv.x - 0.5) * 2.0;
  // the camera: it pushes in as the visitor goes into the screen, then drifts left and right from gesture to gesture
  float push = 1.0 + 0.17 * inside + 0.07 * smoothstep(1.0, 4.4, depth);
  float pan = 0.055 * sin((depth - 1.0) * 1.35) * smoothstep(0.9, 1.6, depth);
  vec2 centre = vec2(0.5, 0.36);
  vec2 q = centre + (uv - centre) / push;
  q.x += pan * (0.6 + 0.8 * side);
  // the two figures stand nearer than the sky between them, so they slide outward faster than it does
  q.x -= sign(uv.x - 0.5) * 0.075 * inside * side * side;
  // and they sway a little as the page moves, the drapery more than the stone
  q.x += 0.009 * sin(q.y * 8.0 + depth * 3.1) * smoothstep(0.2, 0.7, side);
  q.y += 0.006 * sin(q.x * 6.0 - depth * 2.3) * smoothstep(0.2, 0.7, side);
  vec3 ink = texture2D(picture, vec2(q.x, q.y * fit)).rgb;
  float light = dot(ink, vec3(0.299, 0.587, 0.114));
  // a scene dissolves into the plain blue below it instead of ending on a line
  float fade = 1.0 - pow(clamp((uv.y - 0.3) / 0.2, 0.0, 1.0), 1.6);
  light *= fade;
  // a band of light crosses the plate once for every screen scrolled
  float across = uv.x * 0.82 + uv.y * 0.3;
  float band = across - mix(-0.25, 1.35, fract(depth));
  light *= 1.0 + 0.95 * exp(-band * band / 0.02) * step(0.02, depth);
  // The grain flows instead of flickering: the dice themselves drift across the plate as the page moves, down
  // and outward from the middle, in whole pixels so every dot stays sharp. Each grain keeps its number, so a
  // dot travels until it leaves the light, like sand poured over a relief.
  vec2 drift = vec2((uv.x - 0.5) * 150.0 + 26.0 * sin(uv.y * 5.0 + depth), 230.0 + 40.0 * sin(uv.x * 4.0)) * depth;
  vec4 d = texture2D(dice, fract((gl_FragCoord.xy + floor(vec2(drift.x, -drift.y))) / size));
  float roll = fract(d.r * 0.99609375 + d.g * 0.00389099 + depth * 0.03);
  float lit = step(roll, pow(light, 1.25) * 1.12 + 0.012) * 0.933;
  gl_FragColor = vec4(lit);
}`;

/* The desktop picture, drawn by the graphics card so it can change while the page scrolls. Where that is not
   possible (no WebGL, or the visitor asked for less motion) it is the same picture drawn once. */
function LiveWall() {
  const ref = useRef<HTMLCanvasElement>(null);
  const [flat, setFlat] = useState(false);
  useEffect(() => {
    const canvas = ref.current;
    if (!canvas) return;
    const still = window.matchMedia(STILL_QUERY);
    const gl = still.matches
      ? null
      : canvas.getContext("webgl", { premultipliedAlpha: true, antialias: false });
    if (!gl) {
      setFlat(true);
      return;
    }
    const W = canvas.width;
    const H = canvas.height;
    const build = (type: number, source: string) => {
      const shader = gl.createShader(type);
      if (!shader) return null;
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      return gl.getShaderParameter(shader, gl.COMPILE_STATUS) ? shader : null;
    };
    const vertex = build(gl.VERTEX_SHADER, WALL_VERTEX);
    const fragment = build(gl.FRAGMENT_SHADER, WALL_FRAGMENT);
    const program = gl.createProgram();
    if (!vertex || !fragment || !program) {
      setFlat(true);
      return;
    }
    gl.attachShader(program, vertex);
    gl.attachShader(program, fragment);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      setFlat(true);
      return;
    }
    gl.useProgram(program);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const at = gl.getAttribLocation(program, "at");
    gl.enableVertexAttribArray(at);
    gl.vertexAttribPointer(at, 2, gl.FLOAT, false, 0, 0);
    const texture = (unit: number, smooth: boolean) => {
      gl.activeTexture(gl.TEXTURE0 + unit);
      gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, smooth ? gl.LINEAR : gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, smooth ? gl.LINEAR : gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    };
    // every pixel's own random number, in two bytes
    let seed = 20261204;
    const dice = new Uint8Array(W * H * 4);
    for (let i = 0; i < dice.length; i += 4) {
      seed = (seed * 1664525 + 1013904223) >>> 0;
      dice[i] = seed >>> 24;
      dice[i + 1] = (seed >>> 16) & 255;
      dice[i + 3] = 255;
    }
    texture(1, false);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, W, H, 0, gl.RGBA, gl.UNSIGNED_BYTE, dice);
    gl.uniform1i(gl.getUniformLocation(program, "dice"), 1);
    gl.uniform1i(gl.getUniformLocation(program, "picture"), 0);
    gl.uniform2f(gl.getUniformLocation(program, "size"), W, H);
    const depthAt = gl.getUniformLocation(program, "depth");
    if (canvas.parentElement) grainTile(canvas.parentElement, seed);

    let alive = true;
    let ready = false;
    let frame = 0;
    let shown = 0;
    const want = () => window.scrollY / Math.max(1, window.innerHeight);
    const draw = () => {
      frame = 0;
      if (!alive || !ready) return;
      // the picture follows the scroll with a little give, so the grain is still settling when the page stops
      const target = want();
      shown += (target - shown) * 0.09;
      if (Math.abs(target - shown) < 0.0005) shown = target;
      gl.uniform1f(depthAt, shown);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      if (shown !== target) frame = requestAnimationFrame(draw);
    };
    const ask = () => {
      if (!frame) frame = requestAnimationFrame(draw);
    };
    const source = new Image();
    source.onload = () => {
      if (!alive) return;
      texture(0, true);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, source);
      // the scene fills the screen from the top edge and runs off the sides
      const scale = Math.max(W / source.naturalWidth, H / source.naturalHeight);
      gl.uniform1f(gl.getUniformLocation(program, "fit"), H / (source.naturalHeight * scale));
      ready = true;
      shown = want();
      ask();
      canvas.dataset.ready = "";
    };
    source.src = "/hero/wallpaper.webp";
    // no picture to draw: the wall stays its plain blue (the canvas only shows once ready), with no second request
    source.onerror = () => stop();
    const stop = () => {
      alive = false;
      cancelAnimationFrame(frame);
      canvas.removeEventListener("webglcontextlost", lost);
      window.removeEventListener("scroll", ask);
      window.removeEventListener("resize", ask);
    };
    // the graphics card took the context back: stop drawing and show the picture drawn once instead
    const lost = () => {
      stop();
      setFlat(true);
    };
    canvas.addEventListener("webglcontextlost", lost);
    window.addEventListener("scroll", ask, { passive: true });
    window.addEventListener("resize", ask);
    // The context is left to go with the canvas. Losing it here on purpose would break React's development
    // remount, which runs this effect again on the same canvas and would get back a dead context.
    return stop;
  }, []);
  if (flat) return <StippleArt />;
  return <canvas ref={ref} className="vh-stipple" width={1680} height={1040} aria-hidden="true" />;
}

/**
 * The desktop picture: a god hands Athena a laptop, drawn as white grain on blue, the way an engraving is printed.
 * The source is a black-and-white image; each pixel is lit with a probability equal to its brightness, so
 * light and shade become denser and sparser grain. Seeded, so it is the same picture on every visit.
 */
function StippleArt({ src = "/hero/wallpaper.webp", small }: { src?: string; small?: boolean }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const canvas = ref.current;
    const context = canvas?.getContext("2d", { willReadFrequently: true });
    if (!canvas || !context) return;
    const W = canvas.width;
    const H = canvas.height;
    const source = new Image();
    let alive = true;
    source.onload = () => {
      if (!alive) return;
      // the scene fills the screen from the top edge and runs off the sides
      const scale = Math.max(W / source.naturalWidth, H / source.naturalHeight);
      const width = source.naturalWidth * scale;
      context.drawImage(source, (W - width) / 2, 0, width, source.naturalHeight * scale);
      const image = context.getImageData(0, 0, W, H);
      const data = image.data;
      let seed = 20261204;
      for (let at = 0; at < data.length; at += 4) {
        seed = (seed * 1664525 + 1013904223) >>> 0;
        // a scene dissolves into the plain blue below it instead of ending on a line
        const row = Math.floor(at / 4 / W) / H;
        const fade =
          1 - Math.min(1, Math.max(0, (row - (small ? 0.62 : 0.3)) / (small ? 0.34 : 0.2))) ** 1.6;
        const light =
          ((0.299 * data[at] + 0.587 * data[at + 1] + 0.114 * data[at + 2]) / 255) * fade;
        // a little stray grain everywhere, as on a printed plate
        const lit = seed / 4294967296 < Math.pow(light, 1.25) * 1.12 + 0.012;
        data[at] = 255;
        data[at + 1] = 255;
        data[at + 2] = 255;
        data[at + 3] = lit ? 238 : 0;
      }
      context.putImageData(image, 0, 0);
      canvas.dataset.ready = "";
      if (!small && canvas.parentElement) grainTile(canvas.parentElement, seed);
    };
    source.src = src;
    return () => {
      alive = false;
    };
  }, [src, small]);
  return (
    <canvas
      ref={ref}
      className={small ? "vh-mini-wall" : "vh-stipple"}
      width={small ? 1120 : 1680}
      height={small ? 700 : 1040}
      aria-hidden="true"
    />
  );
}

/** The page's ground: the wallpaper's white grain spilling out of the screen onto the dark page, thick at the
    screen's edge and gone a few hundred pixels out. Measured from the screen, so it belongs to the desktop. */
function PageGrain() {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const canvas = ref.current;
    const page = canvas?.parentElement;
    if (!canvas || !page) return;
    const draw = () => {
      // the canvas is fixed to the window, like the pinned hero it surrounds
      const width = canvas.clientWidth;
      const height = canvas.clientHeight;
      const ratio = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.round(width * ratio);
      canvas.height = Math.round(height * ratio);
      const ctx = canvas.getContext("2d");
      if (!ctx) return;
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.clearRect(0, 0, width, height);
      ctx.fillStyle = "#fff";
      // where the screen sits on the page, ignoring the intro's transforms
      let box = { x: width / 2 - 400, y: 300, w: 800, h: 500 };
      const desk = page.querySelector<HTMLElement>(".vh-deskwrap");
      if (desk) {
        let x = 0;
        let y = 0;
        for (
          let node: HTMLElement | null = desk;
          node && node !== page;
          node = node.offsetParent as HTMLElement | null
        ) {
          x += node.offsetLeft;
          y += node.offsetTop;
        }
        box = { x, y, w: desk.offsetWidth, h: desk.offsetHeight };
      }
      /** How far a point is outside the screen, in pixels (0 inside). */
      const away = (x: number, y: number) =>
        Math.hypot(
          Math.max(box.x - x, 0, x - box.x - box.w),
          Math.max(box.y - y, 0, y - box.y - box.h),
        );
      let seed = 20261204;
      const rand = () => (seed = (seed * 1664525 + 1013904223) >>> 0) / 4294967296;
      const dot = (x: number, y: number, r: number, alpha: number) => {
        ctx.globalAlpha = alpha;
        ctx.beginPath();
        ctx.arc(x, y, r, 0, Math.PI * 2);
        ctx.fill();
      };
      const area = width * height;
      for (let n = 0; n < area / 150; n += 1) {
        const x = rand() * width;
        const y = rand() * height;
        const d = away(x, y);
        if (d === 0) continue;
        const keep = Math.exp(-d / 110);
        if (rand() < keep) dot(x, y, 0.6 + rand() * 0.6, 0.09 + keep * 0.22);
      }
    };
    draw();
    const watch = new ResizeObserver(draw);
    watch.observe(page);
    return () => watch.disconnect();
  }, []);
  return <canvas ref={ref} className="vh-grain" aria-hidden="true" />;
}

/** Sample requests and dictated phrases for the apps in the Dock. */
const REACH: { id: ReachId; hue: string }[] = [
  { id: "mail", hue: "#3b9bff" },
  { id: "messages", hue: "#30d158" },
  { id: "calendar", hue: "#ff5a4f" },
  { id: "reminders", hue: "#ff9f0a" },
  { id: "notes", hue: "#ffd60a" },
  { id: "safari", hue: "#5ac8fa" },
  { id: "finder", hue: "#4aa8ff" },
  { id: "video", hue: "#9253ea" },
  { id: "any", hue: "#a8a8b3" },
];

/** Illustrative Dock icons. */
function AppIcon({ id }: { id: ReachId }) {
  const tile = (fill: string) => <rect width="64" height="64" rx="14.5" fill={fill} />;
  switch (id) {
    case "mail":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          <defs>
            <linearGradient id="vh-ic-mail" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stopColor="#3fb2ff" />
              <stop offset="1" stopColor="#0a63e6" />
            </linearGradient>
          </defs>
          {tile("url(#vh-ic-mail)")}
          <rect x="12" y="19" width="40" height="27" rx="5" fill="#fff" />
          <path
            d="m14.5 23 15.2 11.6a3.8 3.8 0 0 0 4.6 0L49.500 23"
            fill="none"
            stroke="#2f8ef5"
            strokeWidth="2.4"
            strokeLinecap="round"
          />
        </svg>
      );
    case "messages":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          <defs>
            <linearGradient id="vh-ic-msg" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stopColor="#66f47e" />
              <stop offset="1" stopColor="#0cbb30" />
            </linearGradient>
          </defs>
          {tile("url(#vh-ic-msg)")}
          <path
            d="M32 15c-11 0-19.500 7-19.500 15.800 0 5 2.800 9.400 7.200 12.300-.4 2.300-1.500 4.300-3.200 5.900 3.600-.2 6.700-1.300 9.200-3.300 2 .6 4.100.9 6.300.9 11 0 19.500-7 19.500-15.800S43 15 32 15Z"
            fill="#fff"
          />
        </svg>
      );
    case "calendar":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          {tile("#fff")}
          <text
            x="32"
            y="21"
            textAnchor="middle"
            fontSize="10.500"
            fontWeight="700"
            letterSpacing="0.6"
            fill="#ff3b30"
          >
            FRI
          </text>
          <text x="32" y="50" textAnchor="middle" fontSize="31" fontWeight="300" fill="#1d1d1f">
            4
          </text>
        </svg>
      );
    case "reminders":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          {tile("#fff")}
          {[
            ["#0a84ff", 19],
            ["#ff453a", 32],
            ["#ff9f0a", 45],
          ].map(([fill, y]) => (
            <g key={y}>
              <circle cx="17.500" cy={y} r="4.200" fill={fill as string} />
              <rect
                x="27"
                y={(y as number) - 1.6}
                width="25"
                height="3.200"
                rx="1.600"
                fill="#d4d4da"
              />
            </g>
          ))}
        </svg>
      );
    case "notes":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          <defs>
            <clipPath id="vh-ic-notes">
              <rect width="64" height="64" rx="14.500" />
            </clipPath>
            <linearGradient id="vh-ic-notes-top" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stopColor="#ffe14d" />
              <stop offset="1" stopColor="#fdc500" />
            </linearGradient>
          </defs>
          <g clipPath="url(#vh-ic-notes)">
            <rect width="64" height="64" fill="#fff" />
            <rect width="64" height="19" fill="url(#vh-ic-notes-top)" />
            <path
              d="M10 31h44M10 41h44M10 51h30"
              stroke="#d6d6dc"
              strokeWidth="2.200"
              strokeLinecap="round"
            />
          </g>
        </svg>
      );
    case "safari":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          <defs>
            <linearGradient id="vh-ic-safari" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stopColor="#34c9ff" />
              <stop offset="1" stopColor="#0a6cf0" />
            </linearGradient>
          </defs>
          {tile("#f4f4f6")}
          <circle cx="32" cy="32" r="22.500" fill="url(#vh-ic-safari)" />
          <path d="M45.500 18.500 35.200 35.200 28.800 28.800Z" fill="#ff453a" />
          <path d="M18.500 45.500 28.800 28.800l6.400 6.400Z" fill="#fff" />
        </svg>
      );
    case "finder":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          <defs>
            <linearGradient id="vh-ic-finder" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stopColor="#7fd0ff" />
              <stop offset="1" stopColor="#2f9bf5" />
            </linearGradient>
          </defs>
          {tile("#f4f4f6")}
          <path
            d="M11 22.500a4.500 4.500 0 0 1 4.500-4.500h9.300a4.500 4.500 0 0 1 3.200 1.300l2.200 2.200H48.500a4.500 4.500 0 0 1 4.500 4.500V27H11Z"
            fill="#2f9bf5"
          />
          <rect x="11" y="25" width="42" height="23" rx="4.500" fill="url(#vh-ic-finder)" />
        </svg>
      );
    case "any":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          {tile("#2a2a2f")}
          <rect
            x="1"
            y="1"
            width="62"
            height="62"
            rx="13.5"
            fill="none"
            stroke="#fff"
            strokeOpacity="0.16"
            strokeWidth="2"
          />
          {[0, 1, 2].flatMap((row) =>
            [0, 1, 2].map((col) => (
              <rect
                key={`${row}-${col}`}
                x={14 + col * 13}
                y={14 + row * 13}
                width="10"
                height="10"
                rx="3"
                fill={
                  [
                    "#3b9bff",
                    "#30d158",
                    "#ff9f0a",
                    "#ff5a4f",
                    "#ffd60a",
                    "#5ac8fa",
                    "#bf5af2",
                    "#d97757",
                    "#fff",
                  ][row * 3 + col]
                }
              />
            )),
          )}
        </svg>
      );
    case "video":
      return (
        <svg viewBox="0 0 64 64" aria-hidden="true">
          <defs>
            <linearGradient id="vh-ic-video" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stopColor="#b18aff" />
              <stop offset="1" stopColor="#6922da" />
            </linearGradient>
          </defs>
          {tile("url(#vh-ic-video)")}
          <path
            fill="#fff"
            fillRule="evenodd"
            d="M12 27H52V46Q52 51 47 51H17Q12 51 12 46ZM28 32V46L40 39Z"
          />
          <g transform="rotate(-10 12 24)" fill="#fff">
            <path d="M12 24V19Q12 15 16 15H52V24Z" />
            <path d="M21 15L16 24M32 15L27 24M43 15L38 24" stroke="#9559eb" strokeWidth="3" />
          </g>
        </svg>
      );
  }
}

/** One sentence at a time, each for a different app: it is heard by the capsule, the app's icon rises out of the
    Dock, and what came of it is shown. Pointing at an icon asks for that app's sentence. */
function Reach() {
  const [assistant, setAssistant] = useState(true);
  const [active, setActive] = useState(() => REACH.findIndex((app) => app.id === "calendar"));
  const [turn, setTurn] = useState(0);
  const [held, setHeld] = useState(false);
  const [seen, setSeen] = useState(false);
  const stageRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const stage = stageRef.current;
    if (!stage) return;
    const observer = new IntersectionObserver(([entry]) => setSeen(entry.isIntersecting), {
      threshold: 0.35,
    });
    observer.observe(stage);
    return () => observer.disconnect();
  }, []);
  useEffect(() => {
    if (!seen || held || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const timer = window.setInterval(() => {
      setActive((n) => (n + 1) % REACH.length);
      setTurn((n) => n + 1);
    }, 4200);
    return () => window.clearInterval(timer);
  }, [seen, held]);
  const pick = (n: number) => {
    setHeld(true);
    if (n === active) return;
    setActive(n);
    setTurn((t) => t + 1);
  };
  const lang = useContext(LangContext);
  const { reach, lessons } = COPY[lang];
  const apps = reach.apps;
  const phrase = assistant ? "ask" : "say";
  const item = { ...REACH[active], ...apps[REACH[active].id] };
  // English is heard word by word; Chinese and Japanese, which have no spaces, phrase by phrase
  const words =
    lang === "en" || typeof Intl.Segmenter !== "function"
      ? item[phrase].split(" ")
      : Array.from(
          new Intl.Segmenter(lang, { granularity: "word" }).segment(item[phrase]),
          (part) => part.segment,
        );
  return (
    <div
      className="vh-say"
      ref={stageRef}
      data-live={seen || undefined}
      style={{ "--hue": item.hue, "--words": words.length } as CSSProperties}
    >
      <div className="vh-say-modes">
        {[false, true].map((task) => (
          <button
            type="button"
            key={String(task)}
            aria-pressed={task === assistant}
            onClick={() => setAssistant(task)}
          >
            {task ? lessons.task.step : lessons.type.step}
          </button>
        ))}
      </div>
      <p className="vh-after-line">{assistant ? reach.taskLine : reach.line}</p>
      <div className="vh-say-stage" key={`${assistant}-${turn}`} aria-live="off">
        <p className="vh-say-line">
          {words.map((word, n) => (
            <span key={n} style={{ "--n": n } as CSSProperties}>
              {n === 0 && <i>{lang === "ja" ? "「" : "“"}</i>}
              {word}
              {n === words.length - 1 && <i>{lang === "ja" ? "」" : "”"}</i>}
            </span>
          ))}
        </p>
        <div className="vh-say-bar">
          <span className="vh-say-wave">
            {Array.from({ length: 13 }, (_, n) => (
              <i key={n} style={{ "--n": n } as CSSProperties} />
            ))}
          </span>
        </div>
        <p className="vh-say-done">
          <i />
          <b>{item.name}</b>
          <span>{assistant ? item.result : item.field}</span>
        </p>
      </div>
      <ul className="vh-dock" onMouseLeave={() => setHeld(false)}>
        <li className="is-ghost" aria-hidden="true" />
        <li className="is-ghost" aria-hidden="true" />
        {REACH.map((app, n) => (
          <li
            key={app.id}
            data-on={n === active || undefined}
            style={{ "--d": Math.min(Math.abs(n - active), 3) } as CSSProperties}
          >
            <button
              type="button"
              aria-label={`${apps[app.id].name}: “${apps[app.id][phrase]}”`}
              aria-pressed={n === active}
              onMouseEnter={() => pick(n)}
              onFocus={() => pick(n)}
              onBlur={() => setHeld(false)}
              onClick={() => pick(n)}
            >
              <span key={n === active ? turn : -1}>
                <AppIcon id={app.id} />
              </span>
            </button>
            <em>{apps[app.id].name}</em>
          </li>
        ))}
        <li className="is-ghost" aria-hidden="true" />
        <li className="is-ghost" aria-hidden="true" />
      </ul>
    </div>
  );
}

/** The closing rehearses the product once: hold the key (pointer, Space, or the real right Option key) and the
    capsule rises while the headline is "said" letter by letter; let go and the download button answers. */
function Closing() {
  const copy = useCopy();
  const [down, setDown] = useState(false);
  const [sent, setSent] = useState(false);
  const since = useRef(0);
  const timer = useRef(0);
  const press = useCallback(() => {
    window.clearTimeout(timer.current);
    since.current = performance.now();
    setSent(false);
    setDown(true);
    window.dispatchEvent(new CustomEvent("vh-cue", { detail: "start" }));
  }, []);
  // a quick tap still shows the capsule for a moment
  const release = useCallback(() => {
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(
      () => {
        setDown(false);
        setSent(true);
        window.dispatchEvent(new CustomEvent("vh-cue", { detail: "done" }));
      },
      Math.max(0, 1600 - (performance.now() - since.current)),
    );
  }, []);
  const sectionRef = useRef<HTMLElement>(null);
  const shown = useRef(false);
  useEffect(() => {
    const section = sectionRef.current;
    if (!section) return;
    const observer = new IntersectionObserver(([entry]) => {
      shown.current = entry.isIntersecting;
    });
    observer.observe(section);
    return () => observer.disconnect();
  }, []);
  useEffect(() => {
    // only a press the key itself started is let go by the key
    let held = false;
    const onDown = (event: KeyboardEvent) => {
      if (event.code !== "AltRight" || event.repeat || !shown.current) return;
      held = true;
      press();
    };
    const onUp = (event: KeyboardEvent) => {
      if (event.code !== "AltRight" || !held) return;
      held = false;
      release();
    };
    window.addEventListener("keydown", onDown);
    window.addEventListener("keyup", onUp);
    return () => {
      window.removeEventListener("keydown", onDown);
      window.removeEventListener("keyup", onUp);
      window.clearTimeout(timer.current);
    };
  }, [press, release]);
  return (
    <section
      className="vh-close"
      ref={sectionRef}
      data-down={down || undefined}
      data-sent={sent || undefined}
    >
      <div className="vh-close-key">
        <span className="vh-close-bar" aria-hidden="true">
          {Array.from({ length: 13 }, (_, n) => (
            <i key={n} style={{ "--n": n } as CSSProperties} />
          ))}
        </span>
        <button
          type="button"
          aria-label={copy.hint.once}
          aria-pressed={down}
          onPointerDown={press}
          onPointerUp={release}
          onPointerLeave={() => down && release()}
          onKeyDown={(event) => {
            if ((event.key === " " || event.key === "Enter") && !event.repeat) press();
          }}
          onKeyUp={(event) => {
            if (event.key === " " || event.key === "Enter") release();
          }}
        >
          <b>⌥</b>
          <span>option</span>
        </button>
      </div>
      <h2 className="vh-h1" lang="en" aria-label={headline.join(" ")}>
        {headline.map((line, index) => (
          <span key={line} aria-hidden="true">
            {Array.from(line).map((letter, n) => (
              <i key={n} style={{ "--n": n + (index ? headline[0].length : 0) } as CSSProperties}>
                {letter}
              </i>
            ))}
          </span>
        ))}
      </h2>
      <Download glass />
    </section>
  );
}

/** The way in: the Mac download and what it needs. `glass` is the hero's clear button; without it the button is
    solid white, for the dark closing section. The download page itself says that the download has started. */
function Download({ glass }: { glass?: boolean }) {
  const copy = useCopy();
  return (
    <div className="vh-get" data-glass={glass || undefined}>
      <a
        className={glass ? "vh-btn" : "vh-close-btn"}
        href="/download"
        onPointerMove={(event) => {
          const box = event.currentTarget.getBoundingClientRect();
          event.currentTarget.style.setProperty("--mx", `${event.clientX - box.left}px`);
          event.currentTarget.style.setProperty("--my", `${event.clientY - box.top}px`);
        }}
      >
        <span>
          <i className="vh-get-mark">
            <AppleGlyph />
          </i>
          {copy.get.button}
        </span>
      </a>
      <p className="vh-get-note">
        <span className="is-idle">
          <span className="vh-get-marks">
            <b>
              <svg viewBox="0 0 16 16" aria-hidden="true">
                <path d="M8 8c-1.200-1.700-2.300-2.500-3.500-2.500a2.500 2.500 0 0 0 0 5c1.200 0 2.300-.8 3.500-2.500s2.300-2.500 3.500-2.500a2.500 2.500 0 0 1 0 5c-1.200 0-2.300-.8-3.500-2.500z" />
              </svg>
              {copy.get.free}
            </b>
            <b>
              <svg viewBox="0 0 16 16" aria-hidden="true">
                <rect x="3.500" y="7" width="9" height="6.500" rx="1.800" />
                <path d="M5.500 7V5.300a2.500 2.500 0 0 1 5 0V7" />
              </svg>
              {copy.get.safe}
            </b>
            <b title={copy.get.agentHint}>
              <svg viewBox="0 0 16 16" aria-hidden="true">
                <path d="M2 7v2m3-5v8m3-10v12m3-9v6m3-4v2" />
              </svg>
              {copy.get.assistant}
            </b>
          </span>
          <i className="vh-get-gap" />
          <span>
            {copy.get.needs}
            <i />
            {copy.get.chip}
          </span>
        </span>
      </p>
    </div>
  );
}

/** After the desktop: the connectors, one line on privacy, and the closing call. */
function After() {
  const copy = useCopy();
  const trust = privacyCopy[useContext(LangContext)];
  return (
    <div className="vh-after">
      <section className="vh-reach" id="apps">
        <h2>{copy.reach.title}</h2>
        <Reach />
        <p className="vh-reach-note">
          {copy.get.agentHint} {copy.reach.disclosure}
        </p>
      </section>

      <section className="vh-trust">
        <h2>{trust.title}</h2>
        <div className="vh-trust-grid">
          <article className="vh-trust-card">
            {/* a Mac with the voice inside it */}
            <div className="vh-trust-art" aria-hidden="true">
              <div className="vh-trust-mac">
                <div className="vh-trust-screen">
                  <span className="vh-trust-bars">
                    {[0.3, 0.55, 0.9, 0.5, 1, 0.65, 0.4, 0.8, 0.35].map((h, i) => (
                      <i key={i} style={{ "--h": h, "--i": i } as CSSProperties} />
                    ))}
                  </span>
                </div>
                <div className="vh-trust-base" />
              </div>
            </div>
            <h3>{trust.local.title}</h3>
            <p>{trust.local.line}</p>
          </article>
          <article className="vh-trust-card">
            {/* the keyboard shortcut for cancelling dictation */}
            <div className="vh-trust-art" aria-hidden="true">
              <div className="vh-trust-confirm">
                <span>{copy.listening}</span>
                <b className="is-yes">Esc</b>
              </div>
            </div>
            <h3>{trust.control.title}</h3>
            <p>{trust.control.line}</p>
          </article>
        </div>
        <a className="vh-trust-link" href="/privacy">
          {trust.link}
        </a>
      </section>

      <Closing />

      <SiteFoot lang={useContext(LangContext)} how="#how" onHow={goHow} />
    </div>
  );
}

/** What is said in each lesson, and what comes of it. Neither repeats a task from the loop above the fold. */
const TYPE_SAID: Word[] = [
  um("um,"),
  w("so"),
  um("like,"),
  w("yesterday"),
  w("I"),
  w("shipped"),
  w("the"),
  um("uh, the"),
  w("onboarding"),
  w("fix,"),
  um("and, um,"),
  w("today"),
  w("I'm"),
  um("you know,"),
  w("on"),
  w("the"),
  um("pricing page, no wait, the"),
  w("checkout"),
  w("page,"),
  um("uh,"),
  w("and"),
  w("no"),
  w("blockers"),
  um("I think"),
];
const TYPE_LINES = [
  "Shipped the onboarding fix yesterday",
  "On the checkout page today",
  "No blockers",
];
const TASK_SAID: Word[] = "Add up this week's signups and draft a reply to Maya"
  .split(" ")
  .map((text) => w(text));
/** The two things that one sentence asks for. `at` and `tick` are seconds after the sentence ends. */
const TASK_STEPS = [
  { done: "Total added", app: "Numbers", at: 0.75, tick: 2.3 },
  { done: "Reply drafted", app: "Messages", at: 2.3, tick: 3.6 },
];
const TASK_TABLE = [
  ["Mon", "164"],
  ["Tue", "201"],
  ["Wed", "187"],
  ["Thu", "232"],
  ["Fri", "250"],
];
const PAGE_SAID: Word[] = "Reply yes, and put it on my calendar".split(" ").map((text) => w(text));
const PERKS = {
  type: ["free", "fast", "lock"],
  task: ["assistant", "total", "reply"],
  page: ["read", "confirm", "calendar"],
} as const;
/** Seconds: when the first word is heard, and how long each word takes. */
const SAY_AT = 1.1;
/** Dictation is heard word by word; a task is one short line, there almost at once. */
const SAY_STEP = { type: 0.05, task: 0.06, page: 0.11 };

/** How long a lesson's sentence takes, and when the round ends (seconds from its start). */
function lessonTiming(kind: "type" | "task" | "page") {
  const said = kind === "page" ? PAGE_SAID : kind === "task" ? TASK_SAID : TYPE_SAID;
  const step = SAY_STEP[kind];
  const stop = SAY_AT + said.length * step + 0.45;
  return { said, step, stop, end: stop + (kind === "type" ? 5.6 : kind === "task" ? 7.6 : 8.4) };
}

/** The small Mac's pointer follows the visible cells and buttons, even on scaled cards. */
function MiniAgent({
  stop,
  plan = "task",
  onTap,
}: {
  stop: number;
  plan?: "task" | "see";
  onTap?: () => void;
}) {
  const agentRef = useRef<HTMLDivElement>(null);
  const arrowRef = useRef<HTMLSpanElement>(null);
  const swarmRef = useRef<HTMLDivElement>(null);
  const [on, setOn] = useState(false);
  const [tap, setTap] = useState(0);
  useEffect(() => {
    const agent = agentRef.current;
    const mini = agent?.parentElement;
    if (!agent || !mini || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    let alive = true;
    let frame = 0;
    const timers: number[] = [];
    const home = { x: mini.clientWidth / 2, y: 34 };
    const at = { ...home };
    const put = (x: number, y: number, lean = 0) => {
      at.x = x;
      at.y = y;
      agent.style.translate = `${x.toFixed(1)}px ${y.toFixed(1)}px`;
      if (arrowRef.current) arrowRef.current.style.rotate = `${lean.toFixed(1)}deg`;
    };
    put(home.x, home.y);
    const wait = (ms: number) =>
      new Promise<void>((done) => timers.push(window.setTimeout(done, ms)));
    const run = (ms: number, onFrame: (p: number) => void) =>
      new Promise<void>((done) => {
        const from = performance.now();
        const tick = (now: number) => {
          if (!alive) return;
          const p = Math.min((now - from) / ms, 1);
          onFrame(p);
          if (p < 1) requestAnimationFrame(tick);
          else done();
        };
        requestAnimationFrame(tick);
      });
    const spot = (selector: string, fx: number, fy: number) => {
      const target = mini.querySelector<HTMLElement>(selector);
      if (!target) return { ...home };
      const screen = mini.getBoundingClientRect();
      const box = target.getBoundingClientRect();
      return {
        x: ((box.left - screen.left + box.width * fx) * mini.clientWidth) / screen.width,
        y: ((box.top - screen.top + box.height * fy) * mini.clientHeight) / screen.height,
      };
    };
    let side = 1;
    const fly = (to: { x: number; y: number }) => {
      const from = { ...at };
      const dx = to.x - from.x;
      const dy = to.y - from.y;
      const far = Math.hypot(dx, dy) || 1;
      side = -side;
      const bow = Math.min(far * 0.3, 70) * side;
      const cx = from.x + dx / 2 + (-dy / far) * bow;
      const cy = from.y + dy / 2 + (dx / far) * bow;
      return run(Math.min(460 + far * 1.3, 900), (p) => {
        const e = p < 0.5 ? 4 * p * p * p : 1 - (-2 * p + 2) ** 3 / 2;
        const u = 1 - e;
        const hx = 2 * u * (cx - from.x) + 2 * e * (to.x - cx);
        const hy = 2 * u * (cy - from.y) + 2 * e * (to.y - cy);
        let turn = (Math.atan2(hy, hx) * 180) / Math.PI + 135;
        turn = ((turn + 540) % 360) - 180;
        put(
          u * u * from.x + 2 * u * e * cx + e * e * to.x,
          u * u * from.y + 2 * u * e * cy + e * e * to.y,
          turn * Math.sin(Math.PI * p) ** 0.7,
        );
      });
    };
    const slide = (to: { x: number; y: number }, ms: number) => {
      const from = { ...at };
      return run(ms, (p) => put(from.x + (to.x - from.x) * p, from.y + (to.y - from.y) * p));
    };
    // the trailing lights, as in the hero
    const dots = Array.from(swarmRef.current?.children ?? []) as HTMLElement[];
    const trail = dots.map(() => ({ ...at }));
    const chase = (now: number) => {
      let lead = at;
      trail.forEach((dot, n) => {
        const orbit = 5 + n * 1.8;
        const turn = now / (260 + n * 70) + n * 1.9;
        const goal = {
          x: lead.x + 10 + Math.cos(turn) * orbit,
          y: lead.y + 12 + Math.sin(turn * 1.3) * orbit,
        };
        const pull = 0.2 - n * 0.028;
        dot.x += (goal.x - dot.x) * pull;
        dot.y += (goal.y - dot.y) * pull;
        dots[n].style.translate = `${dot.x.toFixed(1)}px ${dot.y.toFixed(1)}px`;
        lead = dot;
      });
      frame = requestAnimationFrame(chase);
    };
    frame = requestAnimationFrame(chase);
    void (async () => {
      if (plan === "see") {
        // it only comes out to press what it was allowed to press
        await wait(stop * 1000 + 4300);
        if (!alive) return;
        setOn(true);
        await fly(spot(".vh-see-go", 0.55, 0.55));
        if (!alive) return;
        setTap(1);
        await wait(200);
        if (!alive) return;
        onTap?.();
        await wait(520);
        await fly(home);
        if (alive) setOn(false);
        return;
      }
      await wait(stop * 1000 + 870);
      if (!alive) return;
      setOn(true);
      await fly(spot(".is-table .vh-mini-tr:nth-child(3)", 0.72, 0.5));
      await slide(spot(".is-table .vh-mini-tr.is-total", 0.72, 0.5), 720);
      await wait(120);
      if (!alive) return;
      await fly(spot(".is-chat .vh-mini-draft", 0.23, 0.85));
      if (!alive) return;
      setTap(1);
      await wait(420);
      await fly(home);
      if (alive) setOn(false);
    })();
    return () => {
      alive = false;
      cancelAnimationFrame(frame);
      timers.forEach((timer) => window.clearTimeout(timer));
    };
  }, [stop, plan, onTap]);
  return (
    <>
      <div className="vh-swarm" ref={swarmRef} data-on={on || undefined}>
        <i />
        <i />
        <i />
        <i />
        <i />
      </div>
      <div className="vh-agent" ref={agentRef} data-on={on || undefined}>
        {tap > 0 && <i className="vh-agent-ring" />}
        <span className="vh-agent-in">
          <span className="vh-agent-arrow" ref={arrowRef}>
            <svg key={tap} viewBox="0 0 24 24" aria-hidden="true">
              <path d="M5 3.2 19.4 11a1 1 0 0 1-.1 1.8l-5.6 2-2.4 5.5a1 1 0 0 1-1.9-.2Z" />
            </svg>
          </span>
          <b>OpenHoot</b>
        </span>
      </div>
    </>
  );
}

/** One gesture, taught: the key is pressed, the capsule listens to a rough sentence, and the result lands in the
    example above it. It plays as one timed CSS sequence and starts over every few seconds. */
type LessonKind = Exclude<Scene, "auto" | "out">;
/** Show the actions in this lesson, both on the pinned desktop and under each mobile card. */
function Perks({ on, kind }: { on: boolean; kind: LessonKind }) {
  const words = useCopy();
  const marks = {
    free: (
      <path
        className="is-loop"
        pathLength={100}
        d="M24 24c-3.6-5-6.8-7.5-10.5-7.5a7.5 7.5 0 0 0 0 15c3.7 0 6.9-2.5 10.5-7.5s6.8-7.5 10.5-7.5a7.5 7.5 0 0 1 0 15c-3.7 0-6.9-2.5-10.5-7.5z"
      />
    ),
    fast: <path className="is-bolt" d="M27 5 11 27h11l-2 16 17-23H25.500z" />,
    lock: (
      <>
        <path className="is-shackle" d="M16 21v-6a8 8 0 0 1 16 0v6" />
        <rect className="is-body" x="9.500" y="21" width="29" height="21" rx="5" />
        <circle className="is-hole" cx="24" cy="31.500" r="2.600" />
      </>
    ),
    assistant: <path d="M6 20v8m9-15v22m9-29v36m9-27v18m9-13v8" />,
    total: <path d="M6 41h36M11 33V22m13 11V8m13 25V16" />,
    reply: <path d="M20 9 5 23l15 14v-9c11 0 17 4 22 12-1-15-8-22-22-22Z" />,
    read: (
      <>
        <rect x="5" y="10" width="38" height="28" rx="5" />
        <path d="m7 13 17 13 17-13" />
      </>
    ),
    confirm: (
      <>
        <circle cx="24" cy="24" r="18" />
        <path d="m15 24 6 6 12-13" />
      </>
    ),
    calendar: (
      <>
        <rect x="6" y="10" width="36" height="32" rx="5" />
        <path d="M15 6v8M33 6v8M6 20h36M24 25v12m-6-6h12" />
      </>
    ),
  };
  return (
    <ul className="vh-perks" data-on={on || undefined}>
      {PERKS[kind].map((icon) => (
        <li key={icon} data-icon={icon}>
          <svg viewBox="0 0 48 48" aria-hidden="true">
            {marks[icon]}
          </svg>
          <b>{words.perks[icon]}</b>
        </li>
      ))}
    </ul>
  );
}

const LESSON_STAGE_W = 440;
const LESSON_STAGE_H = 452;

/** A lesson as a card in the page, for phones: it plays while it is on screen and rests when it is not. */
function LessonCard({ kind }: { kind: LessonKind }) {
  const ref = useRef<HTMLDivElement>(null);
  const [seen, setSeen] = useState(false);
  useEffect(() => {
    const node = ref.current;
    if (!node) return;
    const observer = new IntersectionObserver(([entry]) => setSeen(entry.isIntersecting), {
      threshold: 0.35,
    });
    observer.observe(node);
    // the stage is drawn at one size and scaled to the card's width, so it looks the same on every phone
    const fit = () => {
      const panel = node.querySelector<HTMLElement>(".vh-lesson-panel");
      if (!panel) return;
      const style = getComputedStyle(panel);
      const room =
        panel.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
      // a wide, short window (a phone on its side) sets copy and stage side by side, and the stage follows the height
      const wide = window.innerWidth > 720;
      const z = wide ? (window.innerHeight - NAV_H - 40) / LESSON_STAGE_H : room / LESSON_STAGE_W;
      node.style.setProperty("--z", Math.min(Math.max(z, 0.5), 1).toFixed(4));
    };
    fit();
    const sizes = new ResizeObserver(fit);
    sizes.observe(node);
    window.addEventListener("resize", fit);
    return () => {
      window.removeEventListener("resize", fit);
      observer.disconnect();
      sizes.disconnect();
    };
  }, []);
  return (
    <div ref={ref}>
      <Lesson scene={seen ? kind : "auto"} card={kind} />
    </div>
  );
}

function Lesson({ scene, card }: { scene: Scene; card?: LessonKind }) {
  const [round, setRound] = useState(0);
  const [shown, setShown] = useState<LessonKind>(card ?? "type");
  /** The round in which the reply was sent, so the next round starts unsent. */
  const [sentIn, setSentIn] = useState(-1);
  const roundRef = useRef(0);
  roundRef.current = round;
  const markSent = useCallback(() => setSentIn(roundRef.current), []);
  useEffect(() => {
    if (scene === "auto" || scene === "out") return;
    setShown(scene);
    setRound((n) => n + 1);
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const timer = window.setInterval(() => setRound((n) => n + 1), lessonTiming(scene).end * 1000);
    return () => window.clearInterval(timer);
  }, [scene]);
  const page = shown === "page";
  const task = shown !== "type";
  const { said, step, stop, end } = lessonTiming(shown);
  const words = useCopy();
  const copy = words.lessons[page ? "page" : task ? "task" : "type"];
  const voice = (
    <>
      <p className="vh-lesson-said">
        {said.map((word, n) => (
          <span
            key={n}
            className={word.filler ? "is-filler" : undefined}
            style={{ "--n": n } as CSSProperties}
          >
            {word.text}{" "}
          </span>
        ))}
      </p>

      <div className="vh-lesson-bar">
        <i className="vh-lesson-x" />
        <span className="vh-lesson-wave">
          {Array.from({ length: 11 }, (_, n) => (
            <i key={n} style={{ "--n": n } as CSSProperties} />
          ))}
        </span>
        <i className="vh-lesson-ok" />
      </div>
    </>
  );
  return (
    <section
      className="vh-lesson"
      data-card={card}
      data-on={card || (scene !== "auto" && scene !== "out") || undefined}
      aria-hidden={card ? undefined : scene === "auto" || scene === "out"}
    >
      <div className="vh-lesson-panel">
        <div className="vh-lesson-copy">
          <p className="vh-lesson-step">
            <i data-on={shown === "type" || undefined} />
            <i data-on={shown === "task" || undefined} />
            <i data-on={page || undefined} />
            {copy.step}
          </p>
          <h2>{copy.title}</h2>
          <p>{copy.text}</p>
        </div>

        <div
          className="vh-lesson-stage"
          key={`${shown}-${round}`}
          data-task={task || undefined}
          data-see={page || undefined}
          style={
            {
              "--stop": `${stop.toFixed(2)}s`,
              "--step": `${step}s`,
              "--end": `${end.toFixed(2)}s`,
            } as CSSProperties
          }
        >
          {page ? (
            <div className="vh-mini is-see" data-sent={sentIn === round || undefined}>
              <StippleArt src="/hero/wallpaper-desk.webp" small />
              <i className="vh-mini-glow" />
              <i className="vh-mini-ring" />
              <p className="vh-mini-menu">
                <AppleGlyph />
                <b>Mail</b>
                <span>File</span>
                <span>Edit</span>
                <span>View</span>
                <em>Tue 9:41</em>
              </p>
              <div className="vh-mini-island">
                <div className="vh-mini-island-in">
                  <p className="vh-mini-head">
                    <OpenHootIcon size={18} />
                    <span className="is-busy">Send this reply to Sam?</span>
                    <span className="is-done">Sent · Added to Calendar</span>
                  </p>
                  <p className="vh-see-quote">“Yes, see you Friday at 7!”</p>
                  <p className="vh-see-ask">
                    <span>Cancel</span>
                    <b className="vh-see-go">Send</b>
                  </p>
                </div>
              </div>
              {/* what is already on the screen when the visitor speaks */}
              <div className="vh-see-win">
                <p className="vh-mini-bar">
                  <i />
                  <i />
                  <i />
                  <span>Inbox</span>
                </p>
                <p className="vh-see-from">
                  <i>S</i>
                  <b>Sam Rivera</b>
                  <span>Dinner?</span>
                </p>
                <p className="vh-see-body">
                  Are you free for dinner <mark>Friday at 7</mark>? I booked a table at{" "}
                  <mark>Nopa</mark>.
                </p>
                <p className="vh-see-reply">
                  <span>Yes, see you Friday at 7!</span>
                  <em>Reply to Sam</em>
                </p>
                {/* it reads the window: a frame, and a light that passes down it */}
                <i className="vh-see-scan" />
                <b className="vh-see-tag">Reading this window</b>
              </div>
              <div className="vh-see-event">
                <span>
                  Friday<b>7 PM</b>
                </span>
                <div>
                  <b>Dinner with Sam</b>
                  <span>Nopa</span>
                </div>
                <svg viewBox="0 0 24 24" aria-hidden="true">
                  <path d="m6 12 4 4 8-9" />
                </svg>
              </div>
              {scene === "page" && <MiniAgent stop={stop} plan="see" onTap={markSent} />}
              {voice}
            </div>
          ) : task ? (
            <div className="vh-mini">
              <StippleArt src="/hero/wallpaper-desk.webp" small />
              {/* the edge lights up while it has the Mac */}
              <i className="vh-mini-glow" />
              <i className="vh-mini-ring" />
              <p className="vh-mini-pill">
                <i />
                OpenHoot is using your Mac
              </p>
              <p className="vh-mini-menu">
                <AppleGlyph />
                <b className="vh-mini-app">
                  <i>Numbers</i>
                  <i>Messages</i>
                </b>
                <span>File</span>
                <span>Edit</span>
                <span>View</span>
                <em>Tue 9:41</em>
              </p>
              <div className="vh-mini-island">
                <div className="vh-mini-island-in">
                  <p className="vh-mini-head">
                    <OpenHootIcon size={18} />
                    <span className="is-busy">Working on it</span>
                    <span className="is-done">2 things done</span>
                  </p>
                  {TASK_STEPS.map((item) => (
                    <p
                      className="vh-mini-job"
                      key={item.app}
                      style={{ "--at": `${item.at}s`, "--tick": `${item.tick}s` } as CSSProperties}
                    >
                      <i />
                      <b>{item.done}</b>
                      <span>{item.app}</span>
                    </p>
                  ))}
                </div>
              </div>
              <div className="vh-mini-win is-table">
                <p className="vh-mini-bar">
                  <i />
                  <i />
                  <i />
                  <span>Signups this week</span>
                </p>
                <p className="vh-mini-tr is-head">
                  <span />
                  <span>Day</span>
                  <span>Signups</span>
                </p>
                {TASK_TABLE.map(([day, count], n) => (
                  <p className="vh-mini-tr" key={day} style={{ "--n": n } as CSSProperties}>
                    <span>{n + 1}</span>
                    <span>{day}</span>
                    <span>{count}</span>
                  </p>
                ))}
                <p
                  className="vh-mini-tr is-total"
                  style={{ "--n": TASK_TABLE.length } as CSSProperties}
                >
                  <span>{TASK_TABLE.length + 1}</span>
                  <span>Total</span>
                  <span>1,034</span>
                </p>
              </div>
              <div className="vh-mini-win is-chat">
                <p className="vh-mini-bar">
                  <i />
                  <i />
                  <i />
                  <span>Maya</span>
                </p>
                <p className="vh-mini-bubble">How were signups this week?</p>
                <p className="vh-mini-draft">
                  <span>
                    <strong>1,034 signups</strong> this week. <span>Friday led with 250.</span>
                  </span>
                  <i />
                </p>
              </div>
              {scene === "task" && <MiniAgent stop={stop} />}
              {voice}
            </div>
          ) : (
            <div className="vh-lesson-field">
              <p className="vh-lesson-field-bar">
                <i />
                <i />
                <i />
                <span>Standup update</span>
              </p>
              <div className="vh-lesson-field-body">
                <p className="vh-lesson-ghost">
                  <i className="vh-caret" />
                  Type, or tap ⌥ and talk
                </p>
                <ul>
                  {TYPE_LINES.map((line, n) => (
                    <li key={line} style={{ "--n": n } as CSSProperties}>
                      {line}
                    </li>
                  ))}
                </ul>
              </div>
            </div>
          )}

          {!task && (
            <>
              {voice}
              <div className="vh-lesson-row">
                <div className="vh-lesson-key">
                  <b>⌥</b>
                  <span>option</span>
                </div>
                <p className="vh-lesson-hint">
                  <b>{words.hint.once}</b>
                  <span>{words.hint.onceThen}</span>
                </p>
              </div>
            </>
          )}
        </div>
      </div>
      {card ? null : <Perks kind={shown} on={scene !== "auto" && scene !== "out"} />}
    </section>
  );
}

function ResultCard({ result }: { result?: Result }) {
  const last = useRef<Result | undefined>(result);
  if (result) last.current = result;
  const shown = result ?? last.current;
  // a figure in the title counts up as the card opens
  const figure = shown?.tone === "data" ? shown.title.match(/^[\d,]+/)?.[0] : undefined;
  const target = figure ? Number(figure.replace(/,/g, "")) : 0;
  const [count, setCount] = useState(target);
  useEffect(() => {
    if (!result || !target) return;
    let frame = 0;
    const began = performance.now();
    const tick = (now: number) => {
      const t = Math.min((now - began - 350) / 900, 1);
      setCount(Math.round(target * (t <= 0 ? 0 : 1 - (1 - t) ** 3)));
      if (t < 1) frame = requestAnimationFrame(tick);
    };
    frame = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(frame);
  }, [result, target]);
  if (!shown) return null;
  const title = figure
    ? count.toLocaleString("en-US") + shown.title.slice(figure.length)
    : shown.title;
  return (
    <>
      {shown.tone === "map" && <RouteMap live={Boolean(result)} />}
      <div className="vh-isl-card" data-tone={shown.tone} data-live={result ? "" : undefined}>
        <i className="vh-isl-tile">
          {shown.tone === "calendar" ? (
            <>
              <em>THU</em>
              <b>10</b>
            </>
          ) : shown.tone === "data" ? (
            <svg className="vh-isl-chart" viewBox="0 0 28 22" aria-hidden="true">
              {[9, 13, 19, 12, 15, 11, 8].map((height, n) => (
                <rect
                  key={n}
                  x={1 + n * 3.8}
                  y={21 - height}
                  width="2.6"
                  height={height}
                  rx="1.2"
                  className={n === 2 ? "is-best" : undefined}
                  style={{ "--n": n } as CSSProperties}
                />
              ))}
            </svg>
          ) : shown.tone === "map" ? (
            <svg className="vh-isl-msg" viewBox="0 0 24 24" aria-hidden="true">
              <path d="M19.6 4.4 4.9 10.3c-.7.3-.6 1.200.1 1.400l5.500 1.800 1.800 5.500c.2.700 1.100.8 1.400.1Z" />
            </svg>
          ) : shown.tone === "message" ? (
            <svg className="vh-isl-msg" viewBox="0 0 24 24" aria-hidden="true">
              <path d="M12 4.2c-4.7 0-8.5 3.1-8.5 7 0 2.2 1.2 4.1 3.1 5.4-.2 1-.7 2-1.6 2.9 1.7-.1 3.2-.7 4.3-1.6.9.2 1.8.3 2.7.3 4.7 0 8.5-3.1 8.5-7s-3.8-7-8.5-7Z" />
            </svg>
          ) : (
            <svg className="vh-isl-msg" viewBox="0 0 24 24" aria-hidden="true">
              <path d="M8 5v14l11-7Z" />
            </svg>
          )}
        </i>
        <div className="vh-isl-body">
          <b>{title}</b>
          {shown.rows.map((row) => (
            <span key={row}>{row}</span>
          ))}
        </div>
        <span className="vh-isl-go">{shown.action}</span>
      </div>
    </>
  );
}

/** The drive to the airport as a small night map: the bay, a few roads, and the route drawing itself in. */
function RouteMap({ live }: { live: boolean }) {
  return (
    <svg
      className="vh-isl-map"
      viewBox="0 0 516 124"
      data-live={live || undefined}
      aria-hidden="true"
    >
      <rect width="516" height="124" rx="16" className="vh-map-land" />
      <path className="vh-map-water" d="M330 0h186v124h-96c-22-18-12-40-34-58s-46-38-56-66Z" />
      <g className="vh-map-roads">
        <path d="M0 34h150l70 40h120M0 92h120l60-30M70 0v124M170 0l30 124M250 0l-20 124M0 62h60" />
      </g>
      <path
        className="vh-map-way"
        pathLength={1}
        d="M58 96c30-2 52-8 78-22s40-34 72-38 62 10 92 30 44 30 60 34"
      />
      <circle className="vh-map-from" cx="58" cy="96" r="6" />
      <g className="vh-map-to" transform="translate(360 100)">
        <circle r="9" />
        <path d="M0-5.5v11M-5.5-.5 0-2.5l5.5 2M-2.5 4.5 0 3.5l2.5 1" />
      </g>
      <g className="vh-map-eta" transform="translate(206 12)">
        <rect width="70" height="24" rx="12" />
        <text x="35" y="16.5">
          38 min
        </text>
      </g>
      <text className="vh-map-label" x="378" y="104">
        SFO
      </text>
      <text className="vh-map-label is-dim" x="24" y="116">
        Home
      </text>
    </svg>
  );
}

/** Each bar's phase and reach: taller in the middle, like a spoken syllable. */
function barStyle(n: number): CSSProperties {
  const middle = (BARS - 1) / 2;
  const reach =
    0.3 + 0.7 * Math.exp(-(((n - middle) / (BARS / 3.4)) ** 2)) * (n % 3 === 1 ? 0.72 : 1);
  return { "--n": n, "--a": reach.toFixed(2) } as CSSProperties;
}

function ToolbarGlyphs() {
  return (
    <>
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <rect x="2.5" y="4" width="15" height="12" rx="3" />
        <path d="M7.5 4v12" />
      </svg>
      <span className="vh-toolbar-gap" />
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <path d="M3.5 15.5 7.6 5h.8l4.1 10.5M5 12h6M14 15.5V11a2 2 0 0 1 4 0v4.5M14 13h4" />
      </svg>
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <path d="M8.5 6h8M8.5 10h8M8.5 14h8" />
        <circle cx="4.5" cy="6" r="1" />
        <circle cx="4.5" cy="10" r="1" />
        <circle cx="4.5" cy="14" r="1" />
      </svg>
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <rect x="3" y="4" width="14" height="12" rx="2.5" />
        <path d="M3 8.5h14M3 12.3h14M8 8.5V16" />
      </svg>
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <path d="M10 12.5V3.5M6.8 6.2 10 3l3.2 3.2M5 9.5v5.3A1.2 1.2 0 0 0 6.2 16h7.6a1.2 1.2 0 0 0 1.2-1.2V9.5" />
      </svg>
      <svg viewBox="0 0 20 20" aria-hidden="true">
        <circle cx="9" cy="9" r="5" />
        <path d="m13 13 3.5 3.5" />
      </svg>
    </>
  );
}
