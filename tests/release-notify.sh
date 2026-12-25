#!/bin/bash
# Lark release announcements: the live update feed and the webhook are local fixtures.
source "$(dirname "$0")/release-fixture.sh"
export GH_FIXTURE="$WORK" GITHUB_REPOSITORY=example/openhoot GITHUB_SERVER_URL=https://github.com
BASE=https://updates.example.test
WEBHOOK=https://open.feishu.cn/open-apis/bot/v2/hook/0f1e2d3c-fixture
mkdir "$WORK/feeds" "$WORK/posts"
cat > "$WORK/bin/date" <<'STUB'
#!/bin/bash
if [ "${1:-}" = +%s ]; then echo 1763190000; else printf '%s\n' "$FIXTURE_TIME"; fi
STUB
cat > "$WORK/bin/curl" <<'STUB'
#!/bin/bash
set -euo pipefail
config='' data='' url=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --config) config=$2; shift ;;
    --data-binary) data=${2#@}; shift ;;
    --max-time|-H) shift ;;
    -*) ;;
    *) url=$1 ;;
  esac
  shift
done
if [ -n "$config" ]; then
  count=$(( $(cat "$GH_FIXTURE/post-count" 2>/dev/null || echo 0) + 1 ))
  echo "$count" > "$GH_FIXTURE/post-count"
  cp "$config" "$GH_FIXTURE/posts/$count.curl"
  cp "$data" "$GH_FIXTURE/posts/$count.json"
  response=${LARK_RESPONSE:-}
  [ -n "$response" ] || response='{"code":0,"data":{},"msg":"success"}'
  printf '%s\n' "$response"
  exit 0
fi
feed=appcast.xml
if [ "$RELEASE_CHANNEL" = preview ]; then feed=appcast-preview.xml; fi
case "$url" in
  https://updates.example.test/macos/*/"$feed")
    arch=${url#https://updates.example.test/macos/}
    arch=${arch%%/*}
    [ -f "$GH_FIXTURE/feeds/$arch.xml" ] || { echo 'curl: (22) The requested URL returned error: 404' >&2; exit 22; }
    cat "$GH_FIXTURE/feeds/$arch.xml" ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$WORK/bin/date" "$WORK/bin/curl"
# feed <arch> <live build> [<build named by the archive>] serves that arch's live appcast.
feed() {
  printf '<rss><channel><item>\n<sparkle:version>%s</sparkle:version>\n<enclosure url="%s/macos/%s/openhoot-macos-%s-%s-0123456789ab.zip" length="1"/>\n</item></channel></rss>\n' \
    "$2" "$BASE" "$1" "$1" "${3:-$2}" > "$WORK/feeds/$1.xml"
}
notify() { bash scripts/release/notify.sh >"$WORK/output" 2>"$WORK/errors"; }
posts() { cat "$WORK/post-count" 2>/dev/null || echo 0; }
post() { jq -e "$@" "$WORK/posts/$(posts).json" >/dev/null || { cat "$WORK/posts/$(posts).json" >&2; exit 1; }; }
# The announcement links each architecture's DMG at its fixed address, not the update archive.
dmg_line() {
  printf '[{"tag":"text","text":"%s："},{"tag":"a","text":"openhoot-macos-%s.dmg","href":"%s/macos/%s/openhoot-macos-%s.dmg"}]' \
    "$1" "$2" "$BASE" "$2" "$2"
}
git commit -q --allow-empty -m 'Merge pull request #157 from example/henry-lark' -m 'feat(release): 发布成功后通知飞书群'
GITHUB_SHA=$(git rev-parse HEAD)
export GITHUB_SHA GITHUB_EVENT_NAME=push OPENHOOT_UPDATE_BASE_URL="$BASE/"
export RELEASE_CHANNEL=preview RELEASE_VERSION=2026.11.5 RELEASE_BUILD=236 RELEASE_TAG=preview-2026.11.5 RELEASE_ARCHITECTURES=arm64

# Without a webhook nothing is announced and the release still succeeds.
feed arm64 236
notify
grep -q 'not announced' "$WORK/errors"
[ "$(posts)" = 0 ]

# A merge preview announces its arm64 download from the live feed; the webhook stays out of logs.
export OPENHOOT_LARK_WEBHOOK_URL=$WEBHOOK
notify
[ "$(posts)" = 1 ]
grep -qxF "url = \"$WEBHOOK\"" "$WORK/posts/1.curl"
if grep -qF "$WEBHOOK" "$WORK/output" "$WORK/errors"; then echo 'Webhook appeared in logs' >&2; exit 1; fi
post --arg sha "$GITHUB_SHA" --argjson dmg "$(dmg_line 'Apple 芯片（arm64）' arm64)" '
  .msg_type == "post" and (has("sign") | not) and (has("timestamp") | not) and
  .content.post.zh_cn.title == "OpenHoot 预览版 2026.11.5 已发布" and
  .content.post.zh_cn.content == [
    [{tag: "text", text: "构建 236 · 合入 main · "},
      {tag: "a", text: $sha[0:7], href: ("https://github.com/example/openhoot/commit/" + $sha)}],
    [{tag: "text", text: "feat(release): 发布成功后通知飞书群 (#157)"}],
    $dmg,
    [{tag: "text", text: "请下载 OpenHoot 预览版的 DMG，打开后把 OpenHoot.app 拖进「应用程序」。已有用户请先退出应用再替换。"}],
    [{tag: "a", text: "构建记录", href: "https://github.com/example/openhoot/actions/runs/1001"}]
  ]'

# A promoted stable is signed, lists both architectures and links its GitHub Release.
feed arm64 240
feed x64 240
GITHUB_EVENT_NAME=workflow_dispatch GITHUB_REF=refs/tags/openhoot-build-236 RELEASE_CHANNEL=stable RELEASE_BUILD=240 \
  RELEASE_TAG=v2026.11.5 RELEASE_ARCHITECTURES='arm64 x64' OPENHOOT_LARK_WEBHOOK_SECRET=FixtureSecret1 notify
[ "$(posts)" = 2 ]
# Expected signature from Lark's reference: base64(HMAC-SHA256(key="1763190000\nFixtureSecret1", message="")).
post --argjson arm "$(dmg_line 'Apple 芯片（arm64）' arm64)" --argjson intel "$(dmg_line 'Intel（x64）' x64)" '
  .timestamp == "1763190000" and .sign == "tVZ5rqXcivzWE6Fi+1epbfwFlscIgMujcpBJoX1nwVI=" and
  .content.post.zh_cn.title == "OpenHoot 正式版 2026.11.5 已发布" and
  .content.post.zh_cn.content[0][0].text == "构建 240 · 由预览构建 236 转正 · " and
  .content.post.zh_cn.content[2] == $arm and .content.post.zh_cn.content[3] == $intel and
  .content.post.zh_cn.content[4] == [{tag: "text", text: "GitHub Release："},
    {tag: "a", text: "v2026.11.5", href: "https://github.com/example/openhoot/releases/tag/v2026.11.5"}] and
  (.content.post.zh_cn.content[5][0].text | startswith("请下载 OpenHoot 正式版"))'

# A manual preview links its pre-release; a plain commit subject is used as is.
git commit -q --allow-empty -m 'Fix the helper restart'
feed arm64 241
GITHUB_SHA=$(git rev-parse HEAD) GITHUB_EVENT_NAME=workflow_dispatch RELEASE_BUILD=241 notify
[ "$(posts)" = 3 ]
post '.content.post.zh_cn.content[0][0].text == "构建 241 · 手动发布 · " and
  .content.post.zh_cn.content[1] == [{tag: "text", text: "Fix the helper restart"}] and
  .content.post.zh_cn.content[3][1].href == "https://github.com/example/openhoot/releases/tag/preview-2026.11.5"'

# A newer live build supersedes this one; anything else about the feed stops instead of guessing.
feed arm64 237
notify
grep -q 'a newer build is already live' "$WORK/errors"
feed arm64 235
reject bash scripts/release/notify.sh
grep -q 'serves build 235, not 236' "$WORK/errors"
feed arm64 236 235
reject bash scripts/release/notify.sh
grep -q 'names an unexpected archive' "$WORK/errors"
rm "$WORK/feeds/arm64.xml"
reject bash scripts/release/notify.sh
grep -q 'Cannot read the live arm64 update feed' "$WORK/errors"
[ "$(posts)" = 3 ]

# Lark refusals fail the step with Lark's reason; the legacy response shape is accepted.
feed arm64 236
LARK_RESPONSE='{"code":19021,"data":{},"msg":"sign match fail or timestamp is not within one hour from current time"}' \
  reject bash scripts/release/notify.sh
grep -q 'Lark refused the release announcement: sign match fail' "$WORK/errors"
LARK_RESPONSE='<html>Bad Gateway</html>' reject bash scripts/release/notify.sh
grep -q 'Lark refused the release announcement: unexpected response' "$WORK/errors"
LARK_RESPONSE='{"Extra":null,"StatusCode":0,"StatusMessage":"success"}' notify
[ "$(posts)" = 6 ]

# Invalid configuration and release inputs are rejected before anything is sent.
OPENHOOT_LARK_WEBHOOK_URL=https://hooks.example.test/open-apis/bot/v2/hook/x reject bash scripts/release/notify.sh
grep -q 'must be a Lark custom bot webhook' "$WORK/errors"
OPENHOOT_LARK_WEBHOOK_SECRET='not a secret' reject bash scripts/release/notify.sh
RELEASE_CHANNEL=stable RELEASE_TAG=v2026.11.5 reject bash scripts/release/notify.sh
grep -q 'A merge publishes preview only' "$WORK/errors"
RELEASE_TAG=preview-2026.11.4 reject bash scripts/release/notify.sh
RELEASE_ARCHITECTURES=x64 reject bash scripts/release/notify.sh
OPENHOOT_UPDATE_BASE_URL=http://updates.example.test reject bash scripts/release/notify.sh
[ "$(posts)" = 6 ]
echo 'Release notify: live-feed downloads, signing, triggers, supersession and Lark refusals passed'
