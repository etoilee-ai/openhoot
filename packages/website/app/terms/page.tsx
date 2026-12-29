import type { Metadata } from "next";
import { pageMetadata } from "../../lib/product-metadata";
import Link from "next/link";
import {
  LegalMail,
  LegalPage,
  legalEntity,
  type LegalSection,
} from "../../components/legal/legal-page";
import { siteUrl } from "../../lib/site-url";

export const metadata: Metadata = pageMetadata(
  "/terms",
  "Terms of Service — OpenHoot",
  "The terms that apply when you use the OpenHoot website, the Mac app and website services.",
);

const sections: LegalSection[] = [
  {
    id: "agreement",
    title: "Agreement",
    short: "Agreement",
    body: (
      <p>
        These terms are an agreement between you and {legalEntity}, a company incorporated in
        Singapore with its registered address at 60 Paya Lebar Road, #04-16, Paya Lebar Square,
        Singapore 409051 (&ldquo;we&rdquo;, &ldquo;us&rdquo;). They apply when you use the website
        at {siteUrl.host}, the OpenHoot app for Mac and the website services (together,
        &ldquo;OpenHoot&rdquo;). By creating an account or using OpenHoot you accept these terms and
        our <Link href="/privacy">Privacy Policy</Link>. If you use OpenHoot on behalf of an
        organisation, you confirm that you may accept these terms for it.
      </p>
    ),
  },
  {
    id: "service",
    title: "The service",
    short: "The service",
    body: (
      <>
        <p>
          OpenHoot transcribes speech offline and can reuse compatible models already on your Mac.
          You can dictate into other apps and choose whether to polish the text. You can also start
          spoken tasks with Codex or Claude Code installed on your Mac. The website provides
          information, scripted demonstrations and manual downloads.
        </p>
        <p>
          Sharing Mac usage statistics is optional. The checkbox is selected by default during
          first-time setup. You can clear it to keep sharing off. If you leave it selected, sharing
          starts only when you finish setup or choose <strong>Set up later</strong>. Updates
          preserve your existing choice. See our <Link href="/privacy#collect">Privacy Policy</Link>{" "}
          for website and Mac statistics. References to diagnostics settings in these terms apply to
          earlier releases that offered them.
        </p>
      </>
    ),
  },
  {
    id: "accounts",
    title: "Your account",
    short: "Your account",
    body: (
      <>
        <p>
          The Mac app and public website require no OpenHoot account. OpenHoot tasks use your own
          account with the selected agent. Website sign-in is no longer available. If you created an
          account with an earlier service, keep it secure and tell us promptly at <LegalMail /> if
          you believe it has been compromised.
        </p>
      </>
    ),
  },
  {
    id: "plans",
    title: "Third-party usage costs",
    short: "Usage costs",
    body: (
      <>
        <p>
          Transcription and optional text cleanup run locally. OpenHoot tasks can use your
          subscription quota. Your agent provider may charge you under your plan and its terms.
        </p>
      </>
    ),
  },
  {
    id: "acceptable-use",
    title: "Acceptable use",
    short: "Acceptable use",
    body: (
      <>
        <p>You must not use OpenHoot to:</p>
        <ul>
          <li>
            break any law, or infringe anyone&rsquo;s privacy, intellectual property or other
            rights;
          </li>
          <li>
            record or process anyone&rsquo;s speech without the notice or consent the law requires;
          </li>
          <li>
            gain unauthorised access to any system, account or data, or run tasks on machines you
            are not authorised to use;
          </li>
          <li>
            interfere with, overload, probe or circumvent the limits or security of OpenHoot or our
            providers;
          </li>
          <li>
            resell, share or automate access to website services beyond your own use of the OpenHoot
            apps, or reverse engineer it except where the law permits;
          </li>
          <li>
            create harmful, abusive, deceptive or unlawful content, or use OpenHoot in breach of the
            policies of our model and transcription providers.
          </li>
        </ul>
      </>
    ),
  },
  {
    id: "recording",
    title: "Recording and consent",
    short: "Recording consent",
    body: (
      <p>
        You decide when OpenHoot listens. When a capture includes other people, you are responsible
        for telling them and for obtaining any consent required by the laws that apply to you and to
        them, which may require the consent of everyone being recorded. Do not capture conversations
        you are not entitled to record.
      </p>
    ),
  },
  {
    id: "ai-output",
    title: "AI output",
    short: "AI output",
    body: (
      <p>
        Transcripts and polished text are generated automatically and may be incomplete, inaccurate
        or inappropriate. The same applies to answers, summaries, result pages and agent results.
        OpenHoot can mishear speech or misinterpret a task, including words spoken by other people
        in the room. Review output before you rely on it, share it or act on it. OpenHoot output is
        not professional advice.
      </p>
    ),
  },
  {
    id: "tasks-on-mac",
    title: "OpenHoot tasks on your Mac",
    short: "OpenHoot tasks",
    body: (
      <>
        <p>
          When you start a spoken task, OpenHoot can launch coding agents with your Mac user
          account&rsquo;s access. Agents can read and change files, run commands, use the network
          and act through the accounts signed in on that Mac, such as pushing code or opening pull
          requests.
        </p>
        <p>
          Agents can act without asking for approval at each step. Review any requests for
          confirmation. Opening task history does not restart saved work. You are responsible for
          the instructions you give an agent and the results of tasks run on your Mac.
        </p>
      </>
    ),
  },
  {
    id: "third-party",
    title: "Third-party services",
    short: "Third-party services",
    body: (
      <p>
        OpenHoot uses third parties to host the website, distribute downloads and process website
        and optional Mac statistics. Earlier services also used email delivery and sign-in
        providers, as described in our <Link href="/privacy">Privacy Policy</Link>. Coding agents
        such as Codex and Claude Code are provided by their own vendors and are used under your own
        accounts and those vendors&rsquo; terms. We are not responsible for third-party services,
        and your use of them may be subject to their terms.
      </p>
    ),
  },
  {
    id: "content",
    title: "Your content",
    short: "Your content",
    body: (
      <p>
        You own the audio, transcripts, tasks, results and other content you create with OpenHoot
        (&ldquo;your content&rdquo;). You grant us a limited licence to host, copy, transmit and
        process your content only as needed to provide, secure and support OpenHoot for you,
        including through the service providers listed in our Privacy Policy and as described in
        your diagnostics settings. You confirm that you have the rights needed to give us this
        licence.
      </p>
    ),
  },
  {
    id: "termination",
    title: "Suspension, termination and account deletion",
    short: "Ending your account",
    body: (
      <>
        <p>
          You may stop using OpenHoot at any time and request deletion of an earlier website account
          by emailing <LegalMail />. What account deletion removes and what we keep is described in
          our <Link href="/privacy#delete">Privacy Policy</Link>.
        </p>
        <p>
          We may suspend or terminate your access if you breach these terms, if your use creates
          risk or harm for others or for OpenHoot, or if we stop providing OpenHoot. Where
          reasonable, we will tell you in advance. Sections that by their nature should survive
          termination, including Your content, Disclaimers and Limitation of liability, survive.
        </p>
      </>
    ),
  },
  {
    id: "disclaimers",
    title: "Disclaimers",
    short: "Disclaimers",
    body: (
      <p>
        To the extent permitted by law, OpenHoot is provided &ldquo;as is&rdquo; and &ldquo;as
        available&rdquo;, without warranties of any kind, whether express or implied, including
        warranties of merchantability, fitness for a particular purpose, accuracy and
        non-infringement. We do not warrant that OpenHoot will be uninterrupted, error-free or
        secure, or that any output will be accurate.
      </p>
    ),
  },
  {
    id: "liability",
    title: "Limitation of liability",
    short: "Liability",
    body: (
      <>
        <p>
          To the extent permitted by law, we are not liable for any indirect, incidental, special,
          consequential or punitive damages, or for any loss of profits, revenue, data, goodwill or
          business, arising from or related to OpenHoot, including actions taken by coding agents on
          your machines.
        </p>
        <p>
          To the extent permitted by law, our total liability for all claims relating to OpenHoot is
          limited to the greater of the amount you paid us for OpenHoot in the 12 months before the
          claim and US$100. Nothing in these terms limits liability that cannot be limited under
          applicable law.
        </p>
      </>
    ),
  },
  {
    id: "law",
    title: "Governing law",
    short: "Governing law",
    body: (
      <p>
        These terms are governed by the laws of Singapore. You and we submit to the exclusive
        jurisdiction of the courts of Singapore for any dispute arising from or relating to these
        terms or OpenHoot.
      </p>
    ),
  },
  {
    id: "changes",
    title: "Changes to these terms",
    short: "Changes to terms",
    body: (
      <p>
        We may update these terms as OpenHoot changes. We will post the new version on this page
        with a new effective date and take reasonable steps to tell you about material changes
        before they take effect. If you keep using OpenHoot after the changes take effect, you
        accept the updated terms.
      </p>
    ),
  },
  {
    id: "contact",
    title: "Contact",
    short: "Contact",
    body: (
      <p>
        {legalEntity}, 60 Paya Lebar Road, #04-16, Paya Lebar Square, Singapore 409051. Email:{" "}
        <LegalMail />.
      </p>
    ),
  },
];

export default function TermsPage() {
  return (
    <LegalPage
      current="/terms"
      title="Terms of Service"
      effective="15 December 2026"
      sections={sections}
      summary={[
        "The current Mac app transcribes speech offline. The website provides information and downloads without sign-in.",
        "Get the consent the law requires before you record other people.",
        "AI output can be wrong. Check it before you rely on it.",
        "OpenHoot tasks use Codex or Claude Code under your own account. You are responsible for what the agent does on your Mac.",
        "Your content stays yours.",
      ]}
    />
  );
}
