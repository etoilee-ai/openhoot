import type { Lang } from "../../site/site-shell";

const copy = {
  en: {
    title: "Why OpenHoot?",
    speed: "Fast dictation",
    speedLine: "Tap right Option and speak. Your words go straight to the cursor.",
    source: "Open source",
    sourceLine: "Read, change and share the code under the MIT license.",
    repo: "View on GitHub",
    free: "Free to use",
    freeLine: "Dictate without an account or subscription. Agent services may cost extra.",
    local: "Offline and private",
    localLine: "Once the model is downloaded, your Mac transcribes speech offline.",
    privacy: "Privacy policy",
  },
  zh: {
    title: "为什么选择 OpenHoot",
    speed: "速度快",
    speedLine: "按一下右侧 Option 键开始听写，说完就能在光标处看到文字。",
    source: "开源",
    sourceLine: "采用 MIT 许可证，你可以查看、修改和分享源码。",
    repo: "在 GitHub 查看",
    free: "免费使用",
    freeLine: "听写无需注册或订阅。语音助手调用的第三方服务可能收费。",
    local: "本地离线，数据安全",
    localLine: "下载模型后，听写在你的 Mac 上完成，语音无需上传。",
    privacy: "隐私说明",
  },
  ja: {
    title: "OpenHoot が選ばれる理由",
    speed: "すばやく入力",
    speedLine: "右の Option キーを押して話すと、カーソルの位置に文字が入ります。",
    source: "オープンソース",
    sourceLine: "MIT ライセンスのもと、コードを閲覧、変更、再配布できます。",
    repo: "GitHub で見る",
    free: "無料で使える",
    freeLine: "音声入力は登録も月額料金も不要。外部のエージェントには料金がかかる場合があります。",
    local: "オフラインで安心",
    localLine: "モデルのダウンロード後は、音声を外部に送信せず、Mac 上で文字に変換します。",
    privacy: "プライバシーポリシー",
  },
};

const drawings = {
  speed: (
    <>
      <circle cx="72" cy="51" r="39" />
      <circle cx="72" cy="51" r="34" fill="#141819" stroke="#0a0d0e" strokeWidth="2" />
      <path
        d="M49 70a30 30 0 1 1 46 0"
        stroke="#849293"
        strokeWidth="4"
        pathLength="96"
        strokeDasharray="1 3"
      />
      <path d="M51 62a24 24 0 0 1 38-28" fill="none" stroke="currentColor" strokeWidth="3" />
      <g className="vh-gauge">
        <path d="M67 54 95 31 75 57Z" fill="currentColor" stroke="none" />
        <circle cx="72" cy="52" r="5.5" />
        <circle cx="72" cy="52" r="2" fill="currentColor" stroke="none" />
      </g>
      <path d="M63 73h18" stroke="#646e6f" strokeWidth="3" strokeLinecap="round" />
    </>
  ),
  source: (
    <>
      <rect x="39" y="18" width="78" height="56" rx="9" transform="rotate(9 78 46)" />
      <rect x="27" y="26" width="82" height="58" rx="9" />
      <path d="M28 42h80" stroke="#111517" />
      <path d="M37 34h.1m6 0h.1m6 0h.1" stroke="#dee7e5" strokeWidth="3" strokeLinecap="round" />
      <g className="vh-symbol">
        <path d="m56 55-9 8 9 8m24-16 9 8-9 8m-9-19-6 22" />
      </g>
    </>
  ),
  free: (
    <>
      <rect x="40" y="45" width="64" height="41" rx="6" />
      <path d="M41 50h62v6H41z" fill="#080b0d" stroke="none" opacity=".6" />
      <path d="M66 52h12v34H66z" fill="currentColor" stroke="none" opacity=".8" />
      <g className="vh-lid">
        <g className="vh-symbol">
          <path d="M72 35c-19 0-25-6-20-14s17 0 20 14c3-14 15-22 20-14s-1 14-20 14Z" />
        </g>
        <rect x="35" y="35" width="74" height="17" rx="4" />
        <path d="M65 35h14v17H65z" fill="currentColor" stroke="none" />
      </g>
    </>
  ),
  local: (
    <>
      <path d="M72 11c11 8 22 12 34 14v20c0 22-15 37-34 45-19-8-34-23-34-45V25c12-2 23-6 34-14Z" />
      <path
        d="M72 18q14 9 28 12v15q0 25-28 38-28-13-28-38V30q14-3 28-12Z"
        fill="#171c1d"
        stroke="#545d5e"
      />
      <g className="vh-symbol">
        <path d="M63 47v-6a9 9 0 0 1 18 0v6" />
      </g>
      <rect x="57" y="45" width="30" height="22" rx="5" fill="currentColor" stroke="none" />
      <path d="M72 54v5" stroke="#183832" strokeWidth="4" strokeLinecap="round" />
    </>
  ),
};

function Illustration({ name }: { name: keyof typeof drawings }) {
  return (
    <svg
      viewBox="0 0 144 100"
      aria-hidden="true"
      fill={`url(#${name}-face)`}
      stroke={`url(#${name}-rim)`}
    >
      <defs>
        <linearGradient id={`${name}-face`} x2=".25" y2="1">
          <stop stopColor="#646c6c" />
          <stop offset=".44" stopColor="#34393c" />
          <stop offset="1" stopColor="#181b1e" />
        </linearGradient>
        <linearGradient id={`${name}-rim`} x2=".6" y2="1">
          <stop stopColor="#e8f6f3" />
          <stop offset=".5" stopColor="#555c60" />
          <stop offset="1" stopColor="#858e8c" />
        </linearGradient>
      </defs>
      {drawings[name]}
    </svg>
  );
}

export function Highlights({ lang }: { lang: Lang }) {
  const t = copy[lang];
  return (
    <section className="vh-highlights" aria-labelledby="vh-highlights-title">
      <h2 id="vh-highlights-title">{t.title}</h2>
      <div className="vh-highlights-grid">
        <article>
          <Illustration name="speed" />
          <h3>{t.speed}</h3>
          <p>{t.speedLine}</p>
        </article>
        <article>
          <Illustration name="source" />
          <h3>{t.source}</h3>
          <p>{t.sourceLine}</p>
          <a href="https://github.com/etoilee-ai/openhoot">
            {t.repo} <span aria-hidden="true">↗</span>
          </a>
        </article>
        <article>
          <Illustration name="free" />
          <h3>{t.free}</h3>
          <p>{t.freeLine}</p>
        </article>
        <article>
          <Illustration name="local" />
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
