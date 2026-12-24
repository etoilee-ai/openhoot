#!/bin/bash
# Announce a published release in the team's Lark (Feishu) group with the DMG download of every architecture
# whose live update feed now serves this build. Runs after `update-feed`; the webhook never reaches logs
# or command arguments. Without OPENHOOT_LARK_WEBHOOK_URL the release is not announced.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source scripts/release/metadata.sh
[ "$#" = 0 ] || release_fail 'Usage: notify.sh'
WEBHOOK=${OPENHOOT_LARK_WEBHOOK_URL:-}
SECRET=${OPENHOOT_LARK_WEBHOOK_SECRET:-}
if [ -z "$WEBHOOK" ]; then
  echo 'No Lark webhook configured; this release is not announced' >&2
  exit 0
fi
[[ "$WEBHOOK" =~ ^https://open\.(feishu\.cn|larksuite\.com)/open-apis/bot/v2/hook/[A-Za-z0-9-]+$ ]] ||
  release_fail 'OPENHOOT_LARK_WEBHOOK_URL must be a Lark custom bot webhook'
[ -z "$SECRET" ] || [[ "$SECRET" =~ ^[A-Za-z0-9]+$ ]] ||
  release_fail 'OPENHOOT_LARK_WEBHOOK_SECRET must be the bot signing secret'

CHANNEL=${RELEASE_CHANNEL:-} VERSION=${RELEASE_VERSION:-} BUILD=${RELEASE_BUILD:-} TAG=${RELEASE_TAG:-}
ARCHITECTURES=${RELEASE_ARCHITECTURES:-}
case "$CHANNEL" in
  preview) LABEL=预览版; [ "$TAG" = "preview-$VERSION" ] || release_fail 'Release tag does not match the version' ;;
  stable) LABEL=正式版; [ "$TAG" = "v$VERSION" ] || release_fail 'Release tag does not match the version' ;;
  *) release_fail 'Expected preview or stable' ;;
esac
TRIGGER=$(release_trigger "${GITHUB_EVENT_NAME:-}" "${GITHUB_REF:-}" "$CHANNEL") || exit 1
[[ "$VERSION" =~ ^[0-9]{4}\.([1-9]|1[0-2])\.[1-9][0-9]*$ ]] && [[ "$BUILD" =~ ^[1-9][0-9]*$ ]] ||
  release_fail 'Invalid release version/build'
[[ "$ARCHITECTURES" =~ ^arm64( x64)?$ ]] || release_fail 'Expected release architectures'
[[ "${GITHUB_SHA:-}" =~ ^[a-f0-9]{40}$ ]] || release_fail 'Expected a full source SHA'
[[ "${GITHUB_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || release_fail 'GITHUB_REPOSITORY is required'
[[ "${GITHUB_RUN_ID:-}" =~ ^[1-9][0-9]*$ ]] || release_fail 'Expected a workflow run ID'
BASE=${OPENHOOT_UPDATE_BASE_URL:-}
BASE=${BASE%/}
[[ "$BASE" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~-]+)*$ ]] || release_fail 'OPENHOOT_UPDATE_BASE_URL must be an https URL'

# Announce only what testers can download now: the live feed must serve exactly this build. The DMG at the
# fixed address is uploaded just before that feed and replaced only when the feed moves forward.
LINKS='[]'
FEED_NAME=$(release_feed_name "$CHANNEL")
for arch in $ARCHITECTURES; do
  feed=$(curl -fsS --max-time 60 "$BASE/macos/$arch/$FEED_NAME") || release_fail "Cannot read the live $arch update feed"
  live=$(printf '%s\n' "$feed" | sed -n 's|.*<sparkle:version>\([0-9][0-9]*\)</sparkle:version>.*|\1|p' | head -n 1)
  url=$(printf '%s\n' "$feed" | sed -n 's|.*<enclosure url="\([^"]*\)".*|\1|p' | head -n 1)
  [[ "$live" =~ ^[1-9][0-9]*$ ]] || release_fail "The live $arch update feed has no build number"
  if [ "$live" -gt "$BUILD" ]; then
    echo "The live $arch feed already serves build $live; build $BUILD is not announced" >&2
    continue
  fi
  [ "$live" = "$BUILD" ] || release_fail "The live $arch update feed serves build $live, not $BUILD"
  name=${url##*/}
  [ "$url" = "$BASE/macos/$arch/$name" ] && [[ "$name" =~ ^openhoot-macos-$arch-$BUILD-[0-9a-f]{12}\.zip$ ]] ||
    release_fail "The live $arch update feed names an unexpected archive"
  name=openhoot-macos-$arch.dmg
  case "$arch" in arm64) platform='Apple 芯片（arm64）' ;; x64) platform='Intel（x64）' ;; esac
  LINKS=$(printf '%s\n' "$LINKS" | jq -c --arg label "$platform" --arg name "$name" --arg url "$BASE/macos/$arch/$name" \
    '. + [{label: $label, name: $name, url: $url}]')
done
[ "$LINKS" != '[]' ] || { echo 'No Lark announcement: a newer build is already live' >&2; exit 0; }

case "$TRIGGER" in
  merge) ORIGIN='合入 main' ;;
  manual) ORIGIN='手动发布' ;;
  promotion) ORIGIN="由预览构建 ${GITHUB_REF##*/openhoot-build-} 转正" ;;
esac
# GitHub titles merge commits "Merge pull request #N from …" and puts the PR title in the body.
SUBJECT=$(git log -1 --format=%s "$GITHUB_SHA")
MERGE='^Merge pull request #([0-9]+) from '
if [[ "$SUBJECT" =~ $MERGE ]]; then
  pr=${BASH_REMATCH[1]}
  title=$(git log -1 --format=%b "$GITHUB_SHA" | sed -n '/[^[:space:]]/{p;q;}')
  [ -z "$title" ] || SUBJECT="$title (#$pr)"
fi
SERVER=${GITHUB_SERVER_URL:-https://github.com}
RELEASE_URL=
[ "$TRIGGER" = merge ] || RELEASE_URL="$SERVER/$GITHUB_REPOSITORY/releases/tag/$TAG"
SIGNATURE='{}'
if [ -n "$SECRET" ]; then
  # Lark signs with HMAC-SHA256 keyed by "<timestamp>\n<secret>" over an empty message.
  timestamp=$(date +%s)
  sign=$(openssl dgst -sha256 -hmac "$timestamp"$'\n'"$SECRET" -binary </dev/null | base64)
  SIGNATURE=$(jq -n --arg timestamp "$timestamp" --arg sign "$sign" '{timestamp: $timestamp, sign: $sign}')
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/openhoot-notify.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
( umask 077; printf 'url = "%s"\n' "$WEBHOOK" > "$WORK/lark.curl" )
jq -n --arg title "OpenHoot $LABEL $VERSION 已发布" --arg origin "构建 $BUILD · $ORIGIN · " \
  --arg short "${GITHUB_SHA:0:7}" --arg commit "$SERVER/$GITHUB_REPOSITORY/commit/$GITHUB_SHA" \
  --arg subject "$SUBJECT" --argjson links "$LINKS" --arg tag "$TAG" --arg release "$RELEASE_URL" \
  --arg hint "请下载 OpenHoot ${LABEL}的 DMG，打开后把 OpenHoot.app 拖进「应用程序」。已有用户请先退出应用再替换。" \
  --arg run "$SERVER/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" --argjson signature "$SIGNATURE" '
  def text($value): {tag: "text", text: $value};
  def link($label; $href): {tag: "a", text: $label, href: $href};
  $signature + {msg_type: "post", content: {post: {zh_cn: {title: $title, content: (
    [[text($origin), link($short; $commit)], [text($subject)]] +
    ($links | map([text(.label + "："), link(.name; .url)])) +
    (if $release == "" then [] else [[text("GitHub Release："), link($tag; $release)]] end) +
    [[text($hint)], [link("构建记录"; $run)]]
  )}}}}' > "$WORK/message.json"
RESPONSE=$(curl -sS --max-time 30 --config "$WORK/lark.curl" -H 'Content-Type: application/json' \
  --data-binary "@$WORK/message.json") || release_fail 'Cannot reach the Lark webhook'
# Lark answers HTTP 200 with a non-zero code when it refuses a message (signature, keyword, rate limit).
if ! printf '%s\n' "$RESPONSE" | jq -e '(.code // .StatusCode) == 0' >/dev/null 2>&1; then
  reason=$(printf '%s\n' "$RESPONSE" | jq -r '.msg // .StatusMessage // empty' 2>/dev/null || true)
  release_fail "Lark refused the release announcement: ${reason:-unexpected response}"
fi
echo "Announced OpenHoot $LABEL $VERSION ($BUILD) in Lark" >&2
