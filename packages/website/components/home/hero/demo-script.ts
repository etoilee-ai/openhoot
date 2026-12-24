import type { Lang } from "../../site/site-shell";
import { reviewMessage } from "./demo-windows";
import { headline, subtitle } from "../../../lib/home/copy";

export type Word = { text: string; filler?: boolean };
export type Take = { said: Word[]; typed: string };
export type Result = {
  tone: "calendar" | "video" | "message";
  title: string;
  rows: string[];
  action: string;
};

type Script = {
  headline: string[];
  subtitle: string;
  taskHeadline: string[];
  taskSubtitle: string;
  assistantDescription: string;
  stillAssistant: string;
  dictationDemo: string;
  noAccount: string;
  friday: string;
  thursday: string;
  mail: Take;
  duo: Take;
  video: Take;
  dictating: string;
  drafted: string;
  working: string;
  confirm: string;
  sending: string;
  adding: string;
  done: string;
  finding: string;
  removing: string;
  preview: string;
  ready: string;
  sendPrompt: Result;
  meetingResult: Result;
  videoResult: Result;
};

// Mark hesitations in the spoken sample only. The draft is what the recipient would read.
function take(typed: string, ...phrases: string[]): Take {
  return {
    typed,
    said: (phrases.length ? phrases : [typed]).map((text) =>
      text.startsWith("~") ? { text: text.slice(1), filler: true } : { text },
    ),
  };
}

export const scripts: Record<Lang, Script> = {
  en: {
    headline,
    subtitle: subtitle.en,
    taskHeadline: ["Say what you need.", "See it done."],
    taskSubtitle: "Double-tap right Option to give Codex or Claude Code a task on your Mac.",
    assistantDescription:
      "A simulation of Voice Assistant sending a message to Priya, adding a meeting to the calendar and removing the city shot from a video.",
    stillAssistant:
      "Voice Assistant simulation showing a message to Priya and the design review added to the calendar.",
    dictationDemo: "Dictation demo",
    noAccount: "No account",
    friday: "FRI",
    thursday: "THU",
    mail: take(
      "Hi Jonah,\n\nThe contract looks good. I'll sign it tomorrow morning.\n\nThanks!",
      "Hey Jonah, ",
      "~um, ",
      "the contract looks good, ",
      "~uh, ",
      "I'll sign it tomorrow morning, thanks.",
    ),
    duo: take(
      "Tell Priya the design review is Thursday at 2, and add it to my calendar.",
      "~Okay, ",
      "tell Priya the design review is Thursday at two, ",
      "~uh, ",
      "and put it on my calendar.",
    ),
    video: take("Cut the city shot and play it back."),
    dictating: "Dictating",
    drafted: "Reply drafted",
    working: "On it",
    confirm: "Confirm",
    sending: "Sending to Priya",
    adding: "Adding event",
    done: "2 things done",
    finding: "Finding city shot",
    removing: "Removing clip",
    preview: "Preview",
    ready: "Edit ready",
    sendPrompt: {
      tone: "message",
      title: "Send to Priya Shah?",
      rows: [`“${reviewMessage.en}”`, "iMessage"],
      action: "Send",
    },
    meetingResult: {
      tone: "calendar",
      title: "Message sent, event added",
      rows: [
        `To Priya Shah · “${reviewMessage.en}”`,
        "Design review · Thursday, Dec 10 · 2:00 – 3:00 PM",
      ],
      action: "Open",
    },
    videoResult: {
      tone: "video",
      title: "Sea to Sky",
      rows: ["City clip removed", "Coast → Peaks · 4 seconds"],
      action: "Replay",
    },
  },
  zh: {
    headline: ["从想到做到，", "开口就好。"],
    subtitle: subtitle.zh,
    taskHeadline: ["说出任务，", "让助手来办。"],
    taskSubtitle: "双击右侧 ⌥ 键，让 Codex 或 Claude Code 帮你操作 Mac。",
    assistantDescription:
      "语音助手模拟演示。给小周发消息，把评审会加入日历，再剪掉视频里的城市镜头并回放。",
    stillAssistant: "语音助手模拟演示。给小周的消息已发出，设计评审已添加到日历。",
    dictationDemo: "语音输入演示",
    noAccount: "无需注册",
    friday: "周五",
    thursday: "周四",
    mail: take(
      "小林，合同没问题。我明早签字，谢谢！",
      "小林，",
      "~嗯，",
      "合同没问题，",
      "~我明，",
      "我明早签字，谢谢！",
    ),
    duo: take("告诉小周周四下午两点开设计评审会，再帮我加到日历。"),
    video: take("剪掉城市那一段，放给我看。"),
    dictating: "听写中",
    drafted: "回复已写好",
    working: "处理中",
    confirm: "请确认",
    sending: "正在发给小周",
    adding: "正在添加日程",
    done: "已完成两项任务",
    finding: "正在查找城市镜头",
    removing: "正在剪掉片段",
    preview: "预览",
    ready: "剪辑完成",
    sendPrompt: {
      tone: "message",
      title: "发送给小周？",
      rows: [`“${reviewMessage.zh}”`, "信息"],
      action: "发送",
    },
    meetingResult: {
      tone: "calendar",
      title: "消息已发送，日程已添加",
      rows: [`发给小周 · “${reviewMessage.zh}”`, "设计评审 · 12 月 10 日周四 · 14:00 – 15:00"],
      action: "打开",
    },
    videoResult: {
      tone: "video",
      title: "从海岸到云端",
      rows: ["已移除城市镜头", "海岸 → 山峰 · 4 秒"],
      action: "回放",
    },
  },
  ja: {
    headline: ["思いを形に。", "声に出すだけ。"],
    subtitle: subtitle.ja,
    taskHeadline: ["声で頼めば、", "作業が進む。"],
    taskSubtitle: "右の ⌥ キーを2回押して、Mac の作業を Codex や Claude Code に頼めます。",
    assistantDescription:
      "音声アシスタントのシミュレーション。佐藤さんにメッセージを送り、カレンダーに会議を追加し、動画から街のシーンをカットします。",
    stillAssistant:
      "音声アシスタントのシミュレーション。佐藤さんへの送信と予定の追加が完了しました。",
    dictationDemo: "音声入力の例（日本語訳）",
    noAccount: "登録不要",
    friday: "金",
    thursday: "木",
    mail: take(
      "田中さん、契約書は問題ありません。明日の朝に署名します。",
      "田中さん、",
      "~ええと、",
      "契約書は問題ありません。",
      "~あの、",
      "明日の朝に署名します。",
    ),
    duo: take("木曜午後2時のデザインレビューを佐藤さんに伝えて、予定に追加して。"),
    video: take("街のシーンをカットして再生して。"),
    dictating: "音声入力中",
    drafted: "下書きが完成",
    working: "処理中",
    confirm: "確認",
    sending: "佐藤さんに送信中",
    adding: "予定を追加中",
    done: "2件完了",
    finding: "街のシーンを検索中",
    removing: "クリップを削除中",
    preview: "プレビュー",
    ready: "編集完了",
    sendPrompt: {
      tone: "message",
      title: "佐藤さんに送信しますか？",
      rows: [`「${reviewMessage.ja}」`, "メッセージ"],
      action: "送信",
    },
    meetingResult: {
      tone: "calendar",
      title: "送信と予定の追加が完了",
      rows: [
        `佐藤さんへ · 「${reviewMessage.ja}」`,
        "デザインレビュー · 12月10日（木）14:00 – 15:00",
      ],
      action: "開く",
    },
    videoResult: {
      tone: "video",
      title: "海から空へ",
      rows: ["街のクリップを削除しました", "海岸 → 山頂 · 4秒"],
      action: "再生",
    },
  },
};
