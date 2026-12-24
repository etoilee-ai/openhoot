import type { CSSProperties } from "react";
import { OpenHootIcon } from "../../site/openhoot-icon";
import { OPENHOOT_REPOSITORY_URL, type Lang } from "../../site/site-shell";

const copy = {
  en: {
    title: "Why OpenHoot?",
    listening: "Dictating…",
    language: "English and Chinese",
    languageLine:
      "Choose your dictation language in Settings. Turn on live text to see a draft as you speak.",
    source: "Open source",
    sourceLine: "Read, change and share the code under the MIT license.",
    repo: "View on GitHub",
    free: "Free to use",
    freeLine: "Start dictating without creating an account or paying for a subscription.",
    local: "Offline and private",
    localLine:
      "Your Mac transcribes speech and polishes text offline. Turn off cloud proofreading to keep dictation on your Mac.",
    privacy: "Privacy policy",
  },
  zh: {
    title: "为什么选择 OpenHoot",
    listening: "正在听写…",
    language: "中英文听写",
    languageLine: "在设置中选择中文或英文。开启实时文字，边说边看草稿。",
    source: "开源",
    sourceLine: "采用 MIT 许可证，你可以查看、修改和分享源码。",
    repo: "在 GitHub 查看",
    free: "免费使用",
    freeLine: "无需注册账号或购买订阅，就能开始听写。",
    local: "本地离线",
    localLine: "转写和润色都在 Mac 上完成。关闭云端校对，即可完全离线听写。",
    privacy: "隐私说明",
  },
  ja: {
    title: "OpenHoot が選ばれる理由",
    listening: "音声入力中…",
    language: "英語と中国語に対応",
    languageLine:
      "設定で英語か中国語を選択。リアルタイム表示をオンにすると、話しながら下書きを確認できます。",
    source: "オープンソース",
    sourceLine: "MIT ライセンスのもと、コードを閲覧、変更、再配布できます。",
    repo: "GitHub で見る",
    free: "無料で使える",
    freeLine: "アカウント登録や有料プランへの加入なしで、音声入力を始められます。",
    local: "オフラインで安心",
    localLine:
      "文字起こしと文章の整形は Mac 上で行います。クラウド校正をオフにすると、オフラインで音声入力できます。",
    privacy: "プライバシーポリシー",
  },
};

function SourceWindow() {
  return (
    <div className="vh-source-window">
      <div className="vh-source-title">openhoot</div>
      <div className="vh-source-history">
        <svg width="114" height="44" viewBox="0 0 114 44" fill="none">
          <g strokeWidth="2.5">
            <path d="M8 11H106" stroke="#dedee2" />
            <path d="M29 11C41 11 34 33 48 33H67C81 33 74 11 86 11" stroke="#8caeff" />
          </g>
          <g fill="#8caeff">
            <circle cx="48" cy="33" r="4" />
            <circle cx="67" cy="33" r="4" />
          </g>
          <g fill="white">
            {[8, 29, 57, 86, 106].map((x) => (
              <circle key={x} cx={x} cy="11" r="4" />
            ))}
          </g>
        </svg>
        <span>main</span>
      </div>
    </div>
  );
}

export function Highlights({ lang, freeLabel }: { lang: Lang; freeLabel: string }) {
  const t = copy[lang];
  return (
    <section className="vh-highlights" aria-labelledby="vh-highlights-title">
      <h2 id="vh-highlights-title">{t.title}</h2>
      <div className="vh-highlights-grid">
        <article>
          <div className="vh-highlight-art" aria-hidden="true">
            <div className="vh-trust-confirm">
              <span>{t.listening}</span>
              <b>Esc</b>
            </div>
          </div>
          <h3>{t.language}</h3>
          <p>{t.languageLine}</p>
        </article>
        <article>
          <div className="vh-highlight-art" aria-hidden="true">
            <SourceWindow />
          </div>
          <h3>{t.source}</h3>
          <p>{t.sourceLine}</p>
          <a href={OPENHOOT_REPOSITORY_URL}>
            {t.repo} <span aria-hidden="true">↗</span>
          </a>
        </article>
        <article>
          <div className="vh-highlight-art" aria-hidden="true">
            <div className="vh-app-row">
              <OpenHootIcon size={46} tile />
              <span>OpenHoot</span>
              <b>{freeLabel}</b>
            </div>
          </div>
          <h3>{t.free}</h3>
          <p>{t.freeLine}</p>
        </article>
        <article>
          <div className="vh-highlight-art" aria-hidden="true">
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
          <h3>{t.local}</h3>
          <p>{t.localLine}</p>
          <a href="/privacy">
            {t.privacy} <span aria-hidden="true">→</span>
          </a>
        </article>
      </div>
    </section>
  );
}
