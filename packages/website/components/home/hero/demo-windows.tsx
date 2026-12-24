import type { Lang } from "../../site/site-shell";

export const reviewMessage: Record<Lang, string> = {
  en: "The design review is Thursday at 2 PM.",
  zh: "设计评审在周四下午两点。",
  ja: "デザインレビューは木曜の午後2時です。",
};

const copy = {
  en: {
    search: "Search",
    inbox: "Inbox",
    yesterday: "Yesterday",
    today: "Today",
    tuesday: "Tuesday",
    mailTime: "9:12 AM",
    reviewTime: "8:40 AM",
    chatTime: "9:38 AM",
    deckTime: "6:02 PM",
    contact: { name: "Jonah Reyes", avatar: "JR" },
    reviewer: { name: "Priya Shah", avatar: "PS" },
    writer: { name: "Maya Chen", avatar: "MC" },
    editor: "Mia Lee",
    team: { name: "Design team", avatar: "D" },
    contract: "Contract v3, ready to sign?",
    notes: "Notes from the design review",
    onboarding: "Onboarding copy, second pass",
    footage: "Footage for Sea to Sky",
    toMe: "To: me",
    body: "Attached is the final version with the two changes we talked about. Can you confirm before Friday?",
    file: "Contract-v3.pdf",
    send: "Send",
    views: ["Day", "Week", "Month", "Year"],
    days: ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"],
    hours: ["10 AM", "11 AM", "Noon", "1 PM", "2 PM", "3 PM", "4 PM"],
    allDay: "all-day",
    release: "Release week",
    event: "Design review",
    eventTime: "2 – 3 PM",
    staging: "Staging stays frozen until the sync is fixed.",
    feedback: "Sent you the onboarding copy. Tear it apart.",
    icons: "Leo: pushing the new icons tonight",
    to: "To:",
    deck: "The launch deck is in the shared folder.",
    response: "Got it. Looks good to me 👍",
    review: "Are we still doing the design review this week?",
    when: "When is it? I need to block the time.",
    delivered: "Delivered",
  },
  zh: {
    search: "搜索",
    inbox: "收件箱",
    yesterday: "昨天",
    today: "今天",
    tuesday: "周二",
    mailTime: "9:12",
    reviewTime: "8:40",
    chatTime: "9:38",
    deckTime: "18:02",
    contact: { name: "小林", avatar: "林" },
    reviewer: { name: "小周", avatar: "周" },
    writer: { name: "小陈", avatar: "陈" },
    editor: "小李",
    team: { name: "设计组", avatar: "设" },
    contract: "第三版合同可以签了吗？",
    notes: "设计评审记录",
    onboarding: "新手引导文案第二稿",
    footage: "《从海岸到云端》素材",
    toMe: "收件人：我",
    body: "附件是合同终稿。上次说的两处都改好了，能在周五前确认一下吗？",
    file: "合同第三版.pdf",
    send: "发送",
    views: ["日", "周", "月", "年"],
    days: ["周日", "周一", "周二", "周三", "周四", "周五", "周六"],
    hours: ["10:00", "11:00", "12:00", "13:00", "14:00", "15:00", "16:00"],
    allDay: "全天",
    release: "发布周",
    event: "设计评审",
    eventTime: "14:00 – 15:00",
    staging: "同步问题解决前，先别动预发布环境。",
    feedback: "新手引导的文案发你了，尽管提意见。",
    icons: "小方：今晚更新图标",
    to: "收件人：",
    deck: "发布会的幻灯片放在共享文件夹里了。",
    response: "收到，我看没问题 👍",
    review: "这周还开设计评审会吗？",
    when: "几点开始？我先把时间留出来。",
    delivered: "已送达",
  },
  ja: {
    search: "検索",
    inbox: "受信トレイ",
    yesterday: "昨日",
    today: "今日",
    tuesday: "火曜日",
    mailTime: "9:12",
    reviewTime: "8:40",
    chatTime: "9:38",
    deckTime: "18:02",
    contact: { name: "田中さん", avatar: "田" },
    reviewer: { name: "佐藤さん", avatar: "佐" },
    writer: { name: "鈴木さん", avatar: "鈴" },
    editor: "山本さん",
    team: { name: "デザインチーム", avatar: "デ" },
    contract: "契約書の第3版にご署名いただけますか？",
    notes: "デザインレビューの議事録",
    onboarding: "初期設定の案内文（第2稿）",
    footage: "『海から空へ』の映像素材",
    toMe: "宛先：自分",
    body: "先日お話しした2点を修正し、最終版を添付しました。金曜日までにご確認いただけますか？",
    file: "契約書第3版.pdf",
    send: "送信",
    views: ["日", "週", "月", "年"],
    days: ["日", "月", "火", "水", "木", "金", "土"],
    hours: ["10時", "11時", "12時", "13時", "14時", "15時", "16時"],
    allDay: "終日",
    release: "リリース週",
    event: "デザインレビュー",
    eventTime: "14時〜15時",
    staging: "同期の問題が直るまで、検証環境の更新は保留です。",
    feedback: "初期設定の案内文を送りました。感想をぜひ！",
    icons: "山田：今夜アイコンを更新します",
    to: "宛先：",
    deck: "発表用の資料を共有フォルダに入れました。",
    response: "確認しました。いいですね 👍",
    review: "今週のデザインレビューは予定どおりですか？",
    when: "時間を空けておきたいので、何時からか教えてください。",
    delivered: "配信済み",
  },
};

// Day column, start hour (24h) and duration match the simulated December 6–12 week.
const events = [
  { day: 1, start: 10, hours: 0.5, tone: "blue", title: { en: "Standup", zh: "晨会", ja: "朝会" } },
  {
    day: 2,
    start: 13,
    hours: 1,
    tone: "green",
    title: { en: "1:1 with Maya", zh: "和小陈面谈", ja: "鈴木さんと面談" },
  },
  {
    day: 3,
    start: 11,
    hours: 1.5,
    tone: "purple",
    title: { en: "QA sync", zh: "测试进度会", ja: "テスト進捗会議" },
  },
  {
    day: 4,
    start: 10,
    hours: 1,
    tone: "red",
    title: { en: "Launch", zh: "产品发布", ja: "新製品発表" },
  },
  {
    day: 5,
    start: 15,
    hours: 1,
    tone: "orange",
    title: { en: "Retro", zh: "复盘会", ja: "振り返り" },
  },
  {
    day: 1,
    start: 12,
    hours: 1,
    tone: "orange",
    title: { en: "Lunch with Jonah", zh: "和小林吃午饭", ja: "田中さんと昼食" },
  },
  {
    day: 2,
    start: 10,
    hours: 1.5,
    tone: "grey",
    title: { en: "Focus: release notes", zh: "撰写更新说明", ja: "リリースノート作成" },
  },
  {
    day: 3,
    start: 14,
    hours: 1,
    tone: "green",
    title: { en: "Support handoff", zh: "客服交接", ja: "サポート引き継ぎ" },
  },
  {
    day: 5,
    start: 11,
    hours: 1,
    tone: "blue",
    title: { en: "Launch review", zh: "发布总结", ja: "リリース総括" },
  },
  {
    day: 1,
    start: 15,
    hours: 1,
    tone: "purple",
    title: { en: "Pricing page copy", zh: "定价页文案", ja: "料金ページの原稿" },
  },
];

export function MailWindow({
  lang,
  open,
  reply,
  ready,
}: {
  lang: Lang;
  open: boolean;
  reply: string;
  ready: boolean;
}) {
  const c = copy[lang];
  const inbox = [
    [c.contact.name, c.mailTime, c.contract],
    [c.reviewer.name, c.reviewTime, c.notes],
    [c.writer.name, c.yesterday, c.onboarding],
    [c.editor, c.yesterday, c.footage],
  ];
  const parts = lang === "en" ? reply.split(/(?<= )/) : Array.from(reply);
  return (
    <div className="vh-win vh-notes vh-mail" data-open={open || undefined}>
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
          {c.search}
        </div>
        <p className="vh-notes-group">{c.inbox}</p>
        {inbox.map(([sender, time, subject], i) => (
          <div key={sender} className={i === 0 ? "vh-note is-on" : "vh-note"}>
            <b>{sender}</b>
            <span>
              <em>{time}</em> {subject}
            </span>
          </div>
        ))}
      </aside>
      <section className="vh-notes-main">
        <div className="vh-toolbar">
          <ToolbarGlyphs />
        </div>
        <div className="vh-mail-body">
          <h2>{c.contract}</h2>
          <div className="vh-mail-from">
            <i>{c.contact.avatar}</i>
            <p>
              <b>{c.contact.name}</b>
              <span>
                {c.toMe} · {c.mailTime}
              </span>
            </p>
          </div>
          <p>{c.body}</p>
          <span className="vh-mail-file">
            <svg viewBox="0 0 16 16" aria-hidden="true">
              <path d="M4 1.8h5.2L12.5 5v8.2a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V2.8a1 1 0 0 1 1-1Zm5 .2V5h3" />
            </svg>
            {c.file} <em>184 KB</em>
          </span>
          <div className="vh-reply">
            <p className="vh-reply-to">
              <svg viewBox="0 0 16 16" aria-hidden="true">
                <path d="M6.5 4 2.8 7.7l3.7 3.7M3 7.7h6.200a3.800 3.800 0 0 1 3.800 3.800v.5" />
              </svg>
              {c.contact.name}
            </p>
            <p className="vh-doc-live vh-reply-text">
              {parts.map((part, n) => (
                <span key={n}>{part}</span>
              ))}
              <i className="vh-caret" />
            </p>
            <span className="vh-reply-send" data-ready={ready || undefined}>
              {c.send}
            </span>
          </div>
        </div>
      </section>
    </div>
  );
}

export function TaskWindows({
  lang,
  open,
  slot,
  eventOn,
  sent,
  delivered,
}: {
  lang: Lang;
  open: boolean;
  slot: boolean;
  eventOn: boolean;
  sent: boolean;
  delivered: boolean;
}) {
  const c = copy[lang];
  const chats = [
    [c.reviewer, c.chatTime, sent ? reviewMessage[lang] : c.when, "p"],
    [c.contact, c.mailTime, c.staging, "j"],
    [c.writer, c.yesterday, c.feedback, "m"],
    [c.team, c.tuesday, c.icons, "d"],
  ] as const;
  return (
    <>
      {/* Calendar */}
      <div className="vh-win vh-calendar" data-open={open || undefined}>
        <div className="vh-cal-bar">
          <div className="vh-lights">
            <i />
            <i />
            <i />
          </div>
          <h2>
            {lang === "en" ? (
              <>
                December <span>2026</span>
              </>
            ) : (
              <>
                <span>2026年</span>12月
              </>
            )}
          </h2>
          <div className="vh-cal-nav">
            <svg viewBox="0 0 16 16" aria-hidden="true">
              <path d="m9.6 3.8-4 4.2 4 4.2" />
            </svg>
            <span>{c.today}</span>
            <svg viewBox="0 0 16 16" aria-hidden="true">
              <path d="m6.4 3.8 4 4.2-4 4.2" />
            </svg>
          </div>
          <div className="vh-seg">
            {c.views.map((view, i) => (
              <span className={i === 1 ? "is-on" : undefined} key={view}>
                {view}
              </span>
            ))}
          </div>
        </div>
        <div className="vh-cal-days">
          {c.days.map((day, i) => (
            <span key={day}>
              {day} <b>{6 + i}</b>
            </span>
          ))}
        </div>
        <div className="vh-cal-allday">
          <em>{c.allDay}</em>
          <span>{c.release}</span>
        </div>
        <div className="vh-cal-grid">
          {c.hours.map((hour, n) => (
            <em key={hour} style={{ top: n * 60 }}>
              {hour}
            </em>
          ))}
          {events.map((event) => (
            <div
              key={event.title[lang]}
              className={`vh-event is-${event.tone}`}
              style={{
                left: `calc(${event.day} * 100% / 7)`,
                top: (event.start - 10) * 60,
                height: event.hours * 60 - 3,
              }}
            >
              <b>{event.title[lang]}</b>
              {event.hours > 0.5 && <span>{c.hours[event.start - 10]}</span>}
            </div>
          ))}
          <i className="vh-slot" data-on={(slot && !eventOn) || undefined} />
          <div
            className="vh-event is-blue is-new"
            data-on={eventOn || undefined}
            style={{ left: "calc(4 * 100% / 7)", top: 240, height: 57 }}
          >
            <b>{c.event}</b>
            <span>{c.eventTime}</span>
          </div>
        </div>
      </div>

      {/* Messages */}
      <div className="vh-win vh-messages" data-open={open || undefined}>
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
            {c.search}
          </div>
          {chats.map(([contact, time, preview, tone], i) => (
            <div key={tone} className={i === 0 ? "vh-chat is-on" : "vh-chat"}>
              <i className={`vh-av vh-av-${tone}`}>{contact.avatar}</i>
              <div>
                <p>
                  <b>{contact.name}</b>
                  <em>{time}</em>
                </p>
                <span>{preview}</span>
              </div>
            </div>
          ))}
        </aside>
        <section className="vh-msg-main">
          <div className="vh-msg-head">
            <span>{c.to}</span> {c.reviewer.name}
            <svg viewBox="0 0 22 16" aria-hidden="true">
              <rect x="1" y="2.5" width="13" height="11" rx="3" />
              <path d="m14.5 6.6 5-2.6v8l-5-2.6" />
            </svg>
          </div>
          <div className="vh-thread">
            <p className="vh-thread-time">
              <b>iMessage</b> {c.yesterday} {c.deckTime}
            </p>
            <p className="vh-bubble is-mine">{c.deck}</p>
            <p className="vh-bubble">{c.response}</p>
            <p className="vh-thread-time">
              <b>iMessage</b> {c.today} {c.chatTime}
            </p>
            <p className="vh-bubble">{c.review}</p>
            <p className="vh-bubble">{c.when}</p>
            {sent && (
              <>
                <p className="vh-bubble is-mine">{reviewMessage[lang]}</p>
                <p className="vh-delivered" data-on={delivered || undefined}>
                  {c.delivered}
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
    </>
  );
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
