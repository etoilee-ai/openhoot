import type { Metadata } from "next";
import { pageMetadata } from "../../lib/product-metadata";
import Link from "next/link";
import { PrivacyIntro } from "../../components/site/privacy-intro";
import {
  LegalMail,
  LegalPage,
  legalEntity,
  type LegalSection,
} from "../../components/legal/legal-page";
import { siteUrl } from "../../lib/site-url";

export const metadata: Metadata = pageMetadata(
  "/privacy",
  "Privacy Policy — OpenHoot",
  "How OpenHoot collects, uses, discloses and retains personal data on the website and in the Mac app.",
);

const sections: LegalSection[] = [
  {
    id: "who-we-are",
    title: "Who we are",
    short: "Who we are",
    body: (
      <>
        <p>
          OpenHoot is provided by {legalEntity}, a company incorporated in Singapore with its
          registered address at 60 Paya Lebar Road, #04-16, Paya Lebar Square, Singapore 409051
          (&ldquo;we&rdquo;, &ldquo;us&rdquo;). This policy covers the website at {siteUrl.host},
          the OpenHoot app for Mac and the services described below (together,
          &ldquo;OpenHoot&rdquo;).
        </p>
        <p>
          We organise this policy around Singapore&rsquo;s Personal Data Protection Act 2012 (PDPA):
          what we collect, the purposes for which we collect, use and disclose it, how you can
          access and correct it, how you can withdraw consent, and how it is transferred outside
          Singapore. Our Data Protection Officer can be reached at <LegalMail />.
        </p>
      </>
    ),
  },
  {
    id: "collect",
    title: "Personal data we collect",
    short: "Data we collect",
    body: (
      <>
        <h3>Offline dictation on your Mac</h3>
        <p>
          Dictation can work offline without an account. OpenHoot transcribes audio and, if you
          choose, polishes the text on your Mac. It stores settings, models and dictation history
          locally. Cloud proofreading, described below, is a separate feature.
        </p>
        <p>
          When setup first opens, OpenHoot checks installed models and can reuse compatible files in
          the Hugging Face cache on your Mac without an internet connection. It automatically
          downloads missing recommended models from Hugging Face, starting with the speech model and
          then the text polish model.
        </p>
        <p>
          If you quit the app or lose your connection, OpenHoot can automatically resume these
          downloads the next time you open it, even if you selected <strong>Set up later</strong>.
          You can cancel a download or choose other models during setup or in Settings. Cancelled
          downloads do not resume automatically.
        </p>
        <p>
          For both automatic and manual downloads, Hugging Face receives your IP address, the
          requested file name and the model revision. The download request contains no audio or
          transcripts.
        </p>
        <p>
          The app inserts text at the cursor or copies it to the clipboard. The receiving app and
          any clipboard tools you use may handle that text under their own privacy policies.
        </p>
        <h3>Cloud proofreading with Codex</h3>
        <p>
          On supported Macs, proofreading can check a locally transcribed draft for recognition
          errors using your ChatGPT account through Codex. <strong>Enable proofreading</strong> in
          Settings → Capture turns on by default when you first explicitly connect ChatGPT through
          Codex. Detecting Codex, selecting an already connected account or connecting Claude does
          not enable proofreading. If you turn it off, reconnecting keeps it off. Updates preserve
          your choice.
        </p>
        <p>
          When proofreading is enabled, Codex can prepare empty sessions with OpenAI while you
          dictate. Preparation sends no audio or text. OpenHoot checks recognition confidence on
          your Mac. For eligible microphone dictation flagged for review, Codex can send two
          requests to OpenAI under your account:
        </p>
        <ul>
          <li>
            <strong>Astra:</strong> the full microphone recording and the final dictation draft,
            including local polish if it succeeds.
          </li>
          <li>
            <strong>Luna:</strong> the first transcript and the final dictation draft, without
            audio.
          </li>
        </ul>
        <p>
          These requests can use your subscription credits. The first transcript and recording may
          contain words removed by local polish. Neither request includes surrounding editor text,
          copied selections, personal dictionaries or custom polish instructions. OpenHoot excludes
          detected secure input and system audio from cloud proofreading.
        </p>
        <p>
          By default, OpenHoot verifies the draft in the receiving app before sending it for
          proofreading. You can separately choose{" "}
          <strong>Also proofread in fields OpenHoot can&rsquo;t read back</strong> under Settings →
          Capture → Proofreading scope and confirm that wider scope. With that option enabled, an
          eligible recording and draft can be sent even when the editor did not accept the paste. An
          unidentified field may be sensitive. Clipboard managers may see temporary selections used
          to check the text locally.
        </p>
        <p>
          Turn off <strong>Enable proofreading</strong> in Settings → Capture while Codex is
          connected to stop future cloud proofreading requests and clear the wider scope permission.
          Disconnecting Codex stops new cloud proofreading requests while disconnected, but does not
          clear either permission. The switch appears off and is unavailable while disconnected,
          even if proofreading was previously enabled. If you have disconnected and wish to withdraw
          permission, reconnect Codex and turn proofreading off before dictating again. Otherwise,
          previously enabled proofreading and wider scope can resume on reconnection. Turning it off
          cannot recall data already sent. Transcription and optional local polish continue to work
          offline with installed models. Proofreading is independent of optional Mac usage
          statistics.
        </p>
        <h3>Optional spoken tasks</h3>
        <p>
          When you start a spoken task, OpenHoot transcribes your speech locally and passes the
          request to the coding agent you selected on your Mac. The agent may send task data to its
          provider. See <a href="#agents">OpenHoot tasks and coding agents</a> below.
        </p>
        <h3>Local diagnostics</h3>
        <p>
          The app keeps runtime logs and diagnostic records on your Mac. The local request log can
          contain private text. Logs and detailed crash reports stay on your Mac. Check any files
          you choose to send to support for sensitive information.
        </p>
        <h3>Optional Mac statistics</h3>
        <p>
          In preview and stable releases, the <strong>Share usage to help improve OpenHoot</strong>{" "}
          checkbox is selected by default on the last step of first-time setup. You can clear it to
          keep sharing off. If you leave it selected, sharing starts only when you finish setup or
          choose <strong>Set up later</strong>. Updates preserve your existing choice. You can
          change it anytime under <strong>Help improve OpenHoot</strong> in Settings → General.
          Dictation works offline either way.
        </p>
        <p>
          On first launch, OpenHoot creates a random installation identifier and stores it in the
          app preferences on your Mac. The app sends this identifier with new events to{" "}
          {siteUrl.host} only when sharing is on. We use it to measure repeat use across days and
          weeks. It is separate from website visits and accounts.
        </p>
        <p>
          Events include the app version, build number and release channel. We count launches, setup
          outcomes, model installation outcomes, the first successful dictation after sharing
          starts, dictation outcomes, recognition and polish times, polish fallbacks, voice request
          and task outcomes, broad failure categories, crashes and unexpected exits. These events
          never include audio, your spoken words, transcripts, task instructions, execution details,
          results, clipboard contents, screenshots, file paths, logs or crash reports.
        </p>
        <p>
          Turning sharing off cancels pending requests and stops new reports. OpenHoot keeps the
          identifier on your Mac. If you turn sharing back on, the app uses the same identifier, so
          we can link new events to earlier ones. OpenHoot keeps no offline queue and never uploads
          activity that occurred while sharing was off. Turning sharing off does not erase events
          already received.
        </p>
        <h3>Website and downloads</h3>
        <p>
          The public website offers information and downloads without sign-in. It sets no account
          session or device cookies. If you select a language, the site stores that preference in
          your browser. Our hosting and download providers receive requests when you visit the site
          or download a package. Preview and stable Mac releases configured for automatic updates
          check for and download new versions without sending your audio, text or system profile.
        </p>
        <p>
          The website counts visits by page and download requests, including automatic downloads,
          retries, direct links and unavailable downloads. These counts do not tell us whether you
          installed the app. The site uses a random identifier in memory for the current document
          and a separate one for each direct download. It uses no analytics cookies, advertising
          trackers or session recordings. We skip website statistics when your browser sends Global
          Privacy Control or Do Not Track.
        </p>
        <p>
          Our server forwards the limited website and optional Mac events to PostHog in the United
          States. Events have a time of receipt. Our host receives connection details such as your
          IP address and browser or app headers. We use a temporary hash of the address to limit
          requests. We do not forward your IP address, browser headers, full URLs, query strings or
          referring pages to PostHog.
        </p>
        <h3>Records from earlier versions</h3>
        <p>
          Earlier versions of the website and app offered functions that could generate the
          following records. Installing the current Mac app does not delete those records.
        </p>
        <ul>
          <li>
            <strong>Account details:</strong> email address, optional display name, verification
            status, account status and role, and creation and update times.
          </li>
          <li>
            <strong>Sign-in method:</strong> earlier sign-ins used one-time email codes or Google or
            Apple sign-in. For Google and Apple, records included the provider name, account
            identifier and scope granted (Google: <code>openid</code> and <code>email</code>, Apple:{" "}
            <code>email</code>). We did not store Google or Apple tokens or passwords.
          </li>
          <li>
            <strong>Website sessions:</strong> IP address, browser user agent, approximate country,
            region and city derived by the host, and a keyed hash of a random device cookie.
            Sessions lasted 24 hours and the device cookie lasted one year.
          </li>
          <li>
            <strong>Security and audit records:</strong> sign-in, account and permission events
            recorded who acted, on what, from where and when. They excluded sign-in codes, request
            bodies and secrets.
          </li>
          <li>
            <strong>Usage and reliability:</strong> older Mac releases offered optional sharing. In
            releases with a preselected setup checkbox, users could clear it during setup or turn
            off sharing later, which discarded pending events. Shared statistics covered
            installations, launches, updates, dictation and task counts, setup, settings,
            permissions, result views, agent readiness, microphone type, duration and reconnections.
            They also covered crashes and unexpected app or helper exits, including numeric error
            codes.
          </li>
        </ul>
        <p>
          Those events used random installation and event identifiers, timestamps, platform, app
          version, build environment and release channel. They excluded spoken words, task content,
          execution progress and results. Detailed crash reports and runtime logs stayed on the Mac.
          The retention section below also covers historical diagnostics and records from earlier
          online services.
        </p>
      </>
    ),
  },
  {
    id: "use",
    title: "How we use personal data",
    short: "How we use data",
    body: (
      <>
        <ul>
          <li>To transcribe and optionally polish speech locally on your Mac.</li>
          <li>
            To check eligible dictation for recognition errors using Codex when proofreading is
            enabled.
          </li>
          <li>To interpret and carry out spoken tasks you request using your selected agents.</li>
          <li>To run the public website, deliver downloads and respond to support requests.</li>
          <li>
            To understand website traffic and improve downloads, setup, performance and reliability.
          </li>
          <li>
            Earlier services used account and session data for sign-in, verification emails, account
            security and abuse investigations. They also processed the statistics described above.
          </li>
          <li>
            To maintain historical account, billing and diagnostic records as described below and
            meet our legal obligations.
          </li>
        </ul>
      </>
    ),
  },
  {
    id: "disclose",
    title: "Service providers we disclose data to",
    short: "Service providers",
    body: (
      <>
        <p>
          Vercel hosts the public website, Cloudflare delivers the Mac app and Hugging Face serves
          model files for automatic and manual downloads. The table also describes providers used by
          earlier versions. Each receives only what it needs for its role.
        </p>
        <div className="legal-table">
          <table>
            <thead>
              <tr>
                <th scope="col">Provider</th>
                <th scope="col">Role</th>
                <th scope="col">Data it handles</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <td>Cloudflare</td>
                <td>Mac downloads and distribution feeds (R2 storage)</td>
                <td>Requests for the update feed or download</td>
              </tr>
              <tr>
                <td>Hugging Face</td>
                <td>Speech and polish model downloads</td>
                <td>Requested file name, model revision and IP address</td>
              </tr>
              <tr>
                <td>OpenAI</td>
                <td>Cloud proofreading through your connected Codex account</td>
                <td>
                  For eligible dictation, the full microphone recording and final draft for Astra;
                  the first transcript and final draft for Luna
                </td>
              </tr>
              <tr>
                <td>Neon</td>
                <td>Historical records in PostgreSQL</td>
                <td>
                  Website account, session and audit records, historical usage and billing records,
                  diagnostics and transcription evaluation data
                </td>
              </tr>
              <tr>
                <td>Vercel</td>
                <td>Website hosting, event forwarding and earlier account services</td>
                <td>
                  Website and optional Mac statistics requests, including IP addresses. Earlier
                  sign-in sessions also used approximate location.
                </td>
              </tr>
              <tr>
                <td>Resend</td>
                <td>Earlier sign-in emails</td>
                <td>Email address and sign-in code email</td>
              </tr>
              <tr>
                <td>Google and Apple</td>
                <td>Earlier optional sign-in</td>
                <td>Sign-in requests you initiated</td>
              </tr>
              <tr>
                <td>PostHog</td>
                <td>Website and optional Mac statistics</td>
                <td>
                  Page visits, download requests, optional Mac usage and reliability events, random
                  identifiers and event times. Also statistics from earlier versions.
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <p>
          These providers process data under their own terms and privacy policies. We may also
          disclose personal data where required by law, or to protect the rights, safety and
          security of our users and of OpenHoot.
        </p>
      </>
    ),
  },
  {
    id: "agents",
    title: "OpenHoot tasks and coding agents",
    short: "OpenHoot tasks",
    body: (
      <>
        <p>
          OpenHoot uses Codex or Claude Code installed on your Mac to interpret and carry out voice
          tasks. With screen recording permission, OpenHoot can include an image of the active
          window. The agent uses your account and may send task text, screen context, file contents
          and tool results to its provider under that provider&rsquo;s terms and privacy policy.
        </p>
        <p>
          Task history, working files, logs and results can remain on your Mac. Opening history does
          not restart a task.
        </p>
      </>
    ),
  },
  {
    id: "retention",
    title: "How long we keep data",
    short: "Data retention",
    body: (
      <>
        <div className="legal-table">
          <p>
            OpenHoot lists the last 30 days of dictation history on your Mac. It removes older
            entries when it runs. The installation identifier stays in the app preferences on your
            Mac for as long as you keep those preferences, even when sharing is off. The website
            identifier is discarded when the document is unloaded. The PostHog row below covers both
            current and earlier events. Other records from earlier versions are described below.
          </p>
          <table>
            <thead>
              <tr>
                <th scope="col">Data</th>
                <th scope="col">Retention</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <td>Audio</td>
                <td>
                  Mac audio is transcribed locally. Recordings and transcripts sent to OpenAI for
                  cloud proofreading are subject to OpenAI&rsquo;s terms, privacy policy and your
                  account settings. For earlier cloud recordings, missed-audio files were deleted
                  after confirmation or within about one hour.
                </td>
              </tr>
              <tr>
                <td>Synced records</td>
                <td>
                  Until you delete them, they are removed by Auto-delete, or your account is
                  deleted. Deletion markers without content are kept until your account is deleted
                  so that every device removes its copy.
                </td>
              </tr>
              <tr>
                <td>Tasks being handed between your devices</td>
                <td>
                  Task delivery data is removed when the receiving Mac claims the task or the task
                  ends; task status records are removed seven days after the task last changed.
                </td>
              </tr>
              <tr>
                <td>Website sessions</td>
                <td>24 hours.</td>
              </tr>
              <tr>
                <td>App sign-ins</td>
                <td>At most 30 days; ended earlier when you sign out or remove the device.</td>
              </tr>
              <tr>
                <td>Sign-in codes</td>
                <td>Valid for at most 5 minutes.</td>
              </tr>
              <tr>
                <td>Push tokens</td>
                <td>
                  Until the iPhone signs out or is removed, Apple reports the token invalid, or your
                  account is deleted.
                </td>
              </tr>
              <tr>
                <td>Transcription evaluation archive</td>
                <td>
                  Kept without a fixed expiry while your account exists. Deleting your account
                  deletes these replay records. Auto-delete for synced records does not apply to
                  this archive.
                </td>
              </tr>
              <tr>
                <td>Usage and billing records, including diagnostics</td>
                <td>Kept without a fixed expiry, including after account deletion (see below).</td>
              </tr>
              <tr>
                <td>Security and audit records</td>
                <td>Kept without a fixed expiry, including after account deletion.</td>
              </tr>
              <tr>
                <td>Website and Mac statistics and earlier logs in PostHog</td>
                <td>According to the retention settings of our PostHog project.</td>
              </tr>
            </tbody>
          </table>
        </div>
      </>
    ),
  },
  {
    id: "delete",
    title: "Deleting your data",
    short: "Deleting your data",
    body: (
      <>
        <p>
          When you delete a local task record in OpenHoot, files the agent created in its workspace
          stay on your Mac.
        </p>
        <p>
          To delete an earlier website account or request deletion of records collected by a
          previous version of OpenHoot, email <LegalMail />. This includes previously synced
          records, registered devices, push tokens and any analytics profile associated with your
          account. You can also contact us about historical diagnostic text. We verify requests
          before acting on account data.
        </p>
        <p>
          Some audit, usage and billing records may remain for security, accounting or legal
          purposes as described in the retention section. Anonymous statistics are not linked to
          your website account. Remove local records on each device where you kept them.
        </p>
      </>
    ),
  },
  {
    id: "rights",
    title: "Your choices and rights",
    short: "Your rights",
    body: (
      <>
        <ul>
          <li>
            <strong>Access and correction:</strong> you may ask us for the personal data we hold
            about you and how it has been used or disclosed in the past year, and ask us to correct
            it.
          </li>
          <li>
            <strong>Withdrawing consent:</strong> while Codex is connected, turn off Enable
            proofreading in Settings → Capture to stop future cloud proofreading requests and clear
            the wider scope permission. Disconnecting Codex alone does not withdraw these
            permissions. If disconnected, reconnect and turn proofreading off before dictating
            again. Turn off Help improve OpenHoot in Settings → General to stop Mac usage
            statistics. Older releases may put the statistics switch under Privacy. For website
            statistics, enable Global Privacy Control or Do Not Track in your browser. You can also
            contact us to withdraw consent to processing.
          </li>
          <li>
            Send requests to <LegalMail />. We may need to verify your identity, and we respond
            within the time required by applicable law.
          </li>
        </ul>
      </>
    ),
  },
  {
    id: "children",
    title: "Children",
    short: "Children",
    body: (
      <p>
        OpenHoot is not directed to children, and we do not knowingly collect personal data from
        anyone under 18. If you believe a child has given us personal data, contact <LegalMail />{" "}
        and we will delete it.
      </p>
    ),
  },
  {
    id: "transfers",
    title: "Transfers outside Singapore",
    short: "Transfers abroad",
    body: (
      <p>
        Our service providers operate infrastructure in countries outside Singapore, so your
        personal data may be transferred to, stored in and processed in those countries. For
        example, we use PostHog&rsquo;s United States region for website and optional Mac
        statistics. Earlier versions also used it for feature availability checks. When we transfer
        personal data outside Singapore, we take the steps required by the PDPA to ensure that it
        receives a standard of protection comparable to that under the PDPA.
      </p>
    ),
  },
  {
    id: "security",
    title: "Security",
    short: "Security",
    body: (
      <>
        <p>
          The website uses encrypted connections. Access controls and role checks protect historical
          account and administrative records. Authorized staff can access historical diagnostics for
          the purposes described above.
        </p>
        <p>
          Local OpenHoot records and workspaces are protected by your Mac account and operating
          system. Keep your Mac and any third-party agent accounts secure.
        </p>
      </>
    ),
  },
  {
    id: "changes",
    title: "Changes to this policy",
    short: "Policy changes",
    body: (
      <p>
        We may update this policy as OpenHoot changes. We will post the new version on this page
        with a new effective date and take reasonable steps to tell you about material changes
        before they take effect.
      </p>
    ),
  },
  {
    id: "contact",
    title: "Contact",
    short: "Contact",
    body: (
      <p>
        {legalEntity}, 60 Paya Lebar Road, #04-16, Paya Lebar Square, Singapore 409051. Data
        Protection Officer: <LegalMail />. See also our <Link href="/terms">Terms of Service</Link>.
      </p>
    ),
  },
];

export default function PrivacyPage() {
  return (
    <LegalPage
      current="/privacy"
      intro={<PrivacyIntro />}
      title="Privacy Policy"
      effective="25 December 2026"
      sections={sections}
      summary={[
        "The Mac app transcribes and optionally polishes speech offline, without requiring an account.",
        "Cloud proofreading through Codex can send eligible microphone recordings and dictation drafts to OpenAI. First connecting ChatGPT through Codex enables it by default; you can turn it off in Settings → Capture while Codex is connected.",
        "Usage sharing is separate. You can clear the preselected usage sharing checkbox during setup or turn sharing off later in Settings.",
        "During setup, OpenHoot automatically downloads missing recommended models from Hugging Face. You can cancel these downloads.",
        "For spoken tasks, Codex or Claude Code may send task text, screen context and tool results to its provider.",
        "We count page visits and download requests without analytics cookies. PostHog processes website and optional Mac statistics in the United States.",
        "Earlier releases may have created account, usage or task records. Their retention and your rights are described below.",
      ]}
    />
  );
}
