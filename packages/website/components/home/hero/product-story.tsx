"use client";

import { useState } from "react";
import { OpenHootIcon } from "../../site/openhoot-icon";
import type { Lang } from "../../site/site-shell";
import "../../../app/product-story.scss";

const polish = {
  en: {
    title: "Say it your way.",
    line: "Optional polish on your Mac removes repeated words and adds punctuation.",
    examples: "Dictation examples",
    before: "What you said",
    after: "With polish",
    samples: [
      {
        label: "Message",
        said: (
          <>
            I'm <del>um</del> running <del>running</del> late can you save me a seat
          </>
        ),
        typed: "I'm running late. Can you save me a seat?",
      },
      {
        label: "Email",
        said: (
          <>
            Thanks for the draft I'll <del>I'll</del> send my notes <del>uh</del> by Friday
          </>
        ),
        typed: "Thanks for the draft. I'll send my notes by Friday.",
      },
      {
        label: "Note",
        said: (
          <>
            For the trip pack <del>um</del> the map <del>the map</del> the camera and a raincoat
          </>
        ),
        typed: "For the trip, pack the map, the camera and a raincoat.",
      },
    ],
  },
  zh: {
    title: "照平常的方式说",
    line: "开启本地润色，自动去掉重复的词，补上标点。",
    examples: "听写示例",
    before: "你说的话",
    after: "润色后",
    samples: [
      {
        label: "消息",
        said: (
          <>
            我<del>那个</del>可能要晚到<del>晚到</del>十分钟能帮我留个位子吗
          </>
        ),
        typed: "我可能要晚到十分钟，能帮我留个位子吗？",
      },
      {
        label: "邮件",
        said: (
          <>
            初稿收到了谢谢我<del>我</del>周五前把<del>那个</del>修改意见发给你
          </>
        ),
        typed: "初稿收到了，谢谢！我周五前把修改意见发给你。",
      },
      {
        label: "笔记",
        said: (
          <>
            这次出门记得带<del>嗯</del>地图<del>地图</del>相机还有雨衣
          </>
        ),
        typed: "这次出门记得带地图、相机，还有雨衣。",
      },
    ],
  },
  ja: {
    title: "いつもどおりに話すだけ",
    line: "英語と中国語の音声入力では、Mac 上で重複を取り除き、句読点を補えます。",
    examples: "音声入力の例（日本語訳）",
    before: "話した内容",
    after: "整形後",
    samples: [
      {
        label: "メッセージ",
        said: (
          <>
            <del>えっと</del>少し<del>少し</del>遅れます席を取っておいてくれますか
          </>
        ),
        typed: "少し遅れます。席を取っておいてくれますか？",
      },
      {
        label: "メール",
        said: (
          <>
            初稿ありがとうございます<del>あの</del>金曜までに<del>金曜までに</del>修正案を送ります
          </>
        ),
        typed: "初稿ありがとうございます。金曜までに修正案を送ります。",
      },
      {
        label: "メモ",
        said: (
          <>
            旅行に持っていくもの<del>えっと</del>地図<del>地図</del>カメラそれから雨具
          </>
        ),
        typed: "旅行に持っていくもの。地図、カメラ、それから雨具。",
      },
    ],
  },
};

export function DictationStory({ lang }: { lang: Lang }) {
  const [selected, select] = useState(0);
  const t = polish[lang];
  const sample = t.samples[selected];
  return (
    <section className="vh-polish" aria-labelledby="vh-polish-title">
      <h2 id="vh-polish-title">{t.title}</h2>
      <p className="vh-after-line">{t.line}</p>
      <div className="vh-say-modes" role="group" aria-label={t.examples}>
        {t.samples.map(({ label }, index) => (
          <button
            type="button"
            key={label}
            aria-pressed={index === selected}
            onClick={() => select(index)}
          >
            {label}
          </button>
        ))}
      </div>
      <figure>
        <figcaption>{t.examples}</figcaption>
        <div className="vh-polish-compare" aria-live="polite" aria-atomic="true">
          <div>
            <h3>
              <svg
                aria-hidden="true"
                width="22"
                height="20"
                viewBox="0 0 22 20"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                strokeLinecap="round"
              >
                <path d="M1 8v4m4-7v10m4-12v14m4-10v6m4-9v12m4-8v4" />
              </svg>
              {t.before}
            </h3>
            <p key={sample.label}>{sample.said}</p>
          </div>
          <svg
            aria-hidden="true"
            width="36"
            height="36"
            viewBox="0 0 36 36"
            fill="none"
            stroke="currentColor"
            strokeWidth="1.6"
            strokeLinecap="round"
            strokeLinejoin="round"
          >
            <path d="M10 18h16m-7-7 7 7-7 7" />
          </svg>
          <div>
            <h3>
              <OpenHootIcon size={22} /> {t.after}
            </h3>
            <p key={sample.label}>{sample.typed}</p>
          </div>
        </div>
      </figure>
    </section>
  );
}

const assistant = {
  en: {
    title: "From request to result.",
    steps: [
      [
        "Connect an agent",
        "Sign in to Codex or Claude Code on your Mac, then connect it in OpenHoot settings.",
      ],
      ["Say what you need", "Double-tap right Option and speak. Pause to submit your request."],
      [
        "Follow the task",
        "Check progress in Tasks. Answer questions by voice or in writing, or cancel the task.",
      ],
    ],
    access: "Before you start",
    notice:
      "Your agent can edit files and run commands without asking each time. It may send task details, screen context and tool results to its provider and use your subscription quota.",
    privacy: "Privacy policy",
  },
  zh: {
    title: "从开口到完成任务",
    steps: [
      ["连接工具", "在 Mac 上登录 Codex 或 Claude Code，然后在 OpenHoot 设置中连接。"],
      ["说出需求", "连按两下右侧 Option 键，说出你想做的事。说完后稍停片刻即可提交。"],
      ["跟进任务", "在「任务」里查看进度。遇到提问时，可以开口回答或打字回复，也可以取消任务。"],
    ],
    access: "使用前须知",
    notice:
      "所选工具可以修改文件和运行命令，无需每次都征得你的同意。它可能会将任务内容、屏幕信息和工具结果发送给服务商，并消耗你的订阅额度。",
    privacy: "隐私说明",
  },
  ja: {
    title: "依頼から完了まで",
    steps: [
      [
        "エージェントを接続",
        "Mac で Codex または Claude Code にサインインし、OpenHoot の設定で接続します。",
      ],
      [
        "やりたいことを話す",
        "右の Option キーを 2 回押して依頼内容を話します。話し終えて少し待つと送信されます。",
      ],
      [
        "進捗を確認",
        "タスク画面では進捗を確認したり、質問に声や文字で答えたり、タスクをキャンセルしたりできます。",
      ],
    ],
    access: "ご利用の前に",
    notice:
      "エージェントは毎回確認を求めずにファイルの編集やコマンドの実行ができます。依頼内容、画面の情報、ツールの実行結果が提供元に送信され、ご契約プランの利用枠が消費される場合があります。",
    privacy: "プライバシーポリシー",
  },
};

export function AssistantStory({ lang }: { lang: Lang }) {
  const t = assistant[lang];
  return (
    <section className="vh-task-guide" aria-labelledby="vh-task-guide-title">
      <h2 id="vh-task-guide-title">{t.title}</h2>
      <ol>
        {t.steps.map(([title, description]) => (
          <li key={title}>
            <h3>{title}</h3>
            <p>{description}</p>
          </li>
        ))}
      </ol>
      <aside>
        <h3>{t.access}</h3>
        <p>{t.notice}</p>
        <a href="/privacy">
          {t.privacy} <span aria-hidden="true">→</span>
        </a>
      </aside>
    </section>
  );
}
