#!/usr/bin/env bash
set -euo pipefail

# fork 上游同步: 把 fork 的 develop 严格对齐上游 kestra-io/kestra develop,
# 再把工作分支 adrian 对齐到最新 develop 并保留其独有提交。
#
# SYNC_MODE 两种取值:
#   merge  (默认) git merge develop  → 原提交 SHA 不变、不重写历史、普通推送; 多一个 merge commit
#   rebase        git rebase develop → 历史线性; 但 SHA 重写、需 --force-with-lease
# 两种都不丢工作分支的独有提交。
#
# ./scripts/sync.sh --dry-run                      # 先看将做什么
# ./scripts/sync.sh                                # 默认 merge
# SYNC_MODE=rebase ./scripts/sync.sh               # 切 rebase
# UPSTREAM_URL=git@host:o/r.git ./scripts/sync.sh  # 换上游
#
# 安全边界: 上游只读、从不 push; 所有写操作只落自己的 fork; develop 严格等于上游;
# upstream 只获取 develop 且不带 tags, develop 阶段只刷新并推送 origin/develop;
# 工作分支的处理只在 adrian 上做, sync_work 仍按要求对齐并推送该分支。

# ── 可配置项(按项目改这里) ──────────────────────────────────────
UPSTREAM_REMOTE="${UPSTREAM_REMOTE:-upstream}"   # 上游 remote 名
UPSTREAM_URL="${UPSTREAM_URL:-git@github.adrian9778:kestra-io/kestra.git}"  # 上游 URL
MAIN_REMOTE="${MAIN_REMOTE:-origin}"             # 推送目标 remote(fork)
MAIN_BRANCH="${MAIN_BRANCH:-develop}"            # 主分支名(本 fork 与上游的默认分支都是 develop)
DOCS_BRANCH="${DOCS_BRANCH:-adrian}"             # 工作分支名(只在这条分支上做对齐)
SYNC_MODE="${SYNC_MODE:-merge}"                  # merge(默认) | rebase
CODEGRAPH_INDEX="${CODEGRAPH_INDEX:-auto}"       # auto(有 codegraph 才刷) | on(缺则 die) | off(完全不碰)
# 必须被 gitignore 覆盖的工具目录; 加新工具目录只改这一行
IGNORE_DIRS=(".codegraph" ".progress")
# ──────────────────────────────────────────────────────────────

DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

log()  { printf '\033[1;34m[sync]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[sync]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[sync]\033[0m %s\n' "$*" >&2; exit 1; }

run() {   # 统一执行入口: dry-run 只打印, 否则真跑
  if (( DRY_RUN )); then log "(dry-run) $*"; else log "$*"; "$@"; fi
}

[[ "$SYNC_MODE" == "merge" || "$SYNC_MODE" == "rebase" ]] \
  || die "非法 SYNC_MODE='$SYNC_MODE' (支持 merge|rebase)"

cd_to_git_root() {
  local toplevel
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null)" \
    || die "不在 git 仓库里"
  cd "$toplevel"
}

ensure_upstream_remote() {
  if git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then return; fi
  if [[ -z "$UPSTREAM_URL" ]]; then
    die "未配置 $UPSTREAM_REMOTE: 请在脚本顶部设置 UPSTREAM_URL"
  fi
  run git remote add "$UPSTREAM_REMOTE" "$UPSTREAM_URL"
}

STASHED=0
STASH_SHA=""      # 本次脚本压入的那一条 stash 的 SHA; 还原时只弹/只删这一条
stash_workdir() {
  if [[ -z "$(git status --porcelain)" ]]; then STASHED=0; return; fi
  if (( DRY_RUN )); then log "(dry-run) git stash push --include-untracked ..."; STASHED=0; return; fi
  local out
  out="$(git stash push --include-untracked -m "sync.sh auto-stash $(date '+%F %T')")" || die "stash 失败"
  log "$out"
  STASHED=1
  STASH_SHA="$(git rev-parse 'stash@{0}' 2>/dev/null || true)"   # 刚压入的在栈顶, 记下 SHA
}

restore_one_stash() {   # 按 SHA 定位, 只还原/只删自己那条; 有冲突就留在栈里明示, 绝不 clear
  if (( ! STASHED )); then return; fi
  if [[ -z "$STASH_SHA" ]]; then warn "未记录到本次 stash 的 SHA, 跳过自动还原, 请手动 git stash list 检查"; return; fi
  local match
  match="$(git stash list --format='%H %gd' | awk -v s="$STASH_SHA" '$1==s{print $2; exit}')"
  if [[ -z "$match" ]]; then warn "本次 stash 已不在栈中, 跳过还原"; STASHED=0; return; fi
  if git stash apply --index "$match"; then
    git stash drop "$match" >/dev/null 2>&1 || true
    STASHED=0
  else
    warn "stash 还原有冲突, 本次改动仍完整保留在 $match, 请手动处理(不要 git stash clear)"
  fi
}
restore_stash() { restore_one_stash; }   # 成功路径调用; 失败路径 restore_on_failure 里也调它

BACKUP_BRANCH=""   # 本次建的 <工作分支>-backup; 成功后清理, 失败保留

cleanup_backup() {   # 仅成功路径调用
  if [[ -n "$BACKUP_BRANCH" ]] && git show-ref --verify -q "refs/heads/$BACKUP_BRANCH"; then
    run git branch -D "$BACKUP_BRANCH"
  fi
}

restore_on_failure() {
  local rc=$?
  trap - EXIT
  git rebase --abort >/dev/null 2>&1 || true    # 先清冲突中间态: 不清掉后面的 checkout 与 stash 都做不动
  git merge --abort >/dev/null 2>&1 || true
  if git show-ref --verify -q "refs/heads/$DOCS_BRANCH"; then   # 无条件回工作分支: 不看起步分支、不看标志位
    git checkout -f "$DOCS_BRANCH" >/dev/null 2>&1 || true
  fi
  if [[ -n "$BACKUP_BRANCH" ]] && git show-ref --verify -q "refs/heads/$BACKUP_BRANCH"; then
    git reset --hard "$BACKUP_BRANCH" >/dev/null 2>&1 || true
  else
    git reset --hard >/dev/null 2>&1 || true
  fi
  if (( STASHED )); then
    warn "中途失败(rc=$rc), 恢复现场与 stash 改动"
    restore_one_stash
  fi
  if [[ -n "$BACKUP_BRANCH" ]]; then
    warn "$DOCS_BRANCH 已恢复到同步前状态, $BACKUP_BRANCH 保留作回滚锚点, 确认后 git branch -D $BACKUP_BRANCH"
  fi
  exit "$rc"
}

sync_main() {
  run git fetch --no-tags "$UPSTREAM_REMOTE" \
    "+refs/heads/${MAIN_BRANCH}:refs/remotes/${UPSTREAM_REMOTE}/${MAIN_BRANCH}"
  run git fetch --no-tags "$MAIN_REMOTE" \
    "+refs/heads/${MAIN_BRANCH}:refs/remotes/${MAIN_REMOTE}/${MAIN_BRANCH}"
  if (( DRY_RUN )); then
    log "(dry-run) 跳过 $MAIN_BRANCH 与上游比对/硬重置(需要真实 fetch 后的新 ref)"
    run git push --force-with-lease --no-follow-tags "$MAIN_REMOTE" "$MAIN_BRANCH"
    return
  fi
  local local_main upstream_main
  local_main="$(git rev-parse "$MAIN_BRANCH")"
  upstream_main="$(git rev-parse "$UPSTREAM_REMOTE/$MAIN_BRANCH")"
  if [[ "$local_main" == "$upstream_main" ]]; then
    log "$MAIN_BRANCH 已与上游一致"
  else
    local ahead
    ahead="$(git rev-list --count "${UPSTREAM_REMOTE}/${MAIN_BRANCH}..${MAIN_BRANCH}")"
    if [[ "$ahead" -gt 0 ]]; then
      warn "本地 $MAIN_BRANCH 有 $ahead 个 fork 独有提交, 将被 reset --hard 丢弃(reflog 可找回)"
    fi
    run git checkout "$MAIN_BRANCH"
    run git reset --hard "$UPSTREAM_REMOTE/$MAIN_BRANCH"
  fi
  run git push --force-with-lease --no-follow-tags "$MAIN_REMOTE" "$MAIN_BRANCH"
}

sync_work() {
  if ! git show-ref --verify -q "refs/heads/$DOCS_BRANCH"; then
    if git ls-remote --exit-code --heads "$MAIN_REMOTE" "$DOCS_BRANCH" >/dev/null 2>&1; then
      run git checkout -b "$DOCS_BRANCH" "$MAIN_REMOTE/$DOCS_BRANCH"
    else
      run git checkout -b "$DOCS_BRANCH"
      run git push -u "$MAIN_REMOTE" "$DOCS_BRANCH"
    fi
    return
  fi
  run git checkout "$DOCS_BRANCH"
  run git fetch "$MAIN_REMOTE" --prune
  if git ls-remote --exit-code --heads "$MAIN_REMOTE" "$DOCS_BRANCH" >/dev/null 2>&1; then
    [[ "$(git rev-parse "$DOCS_BRANCH")" == "$(git rev-parse "$MAIN_REMOTE/$DOCS_BRANCH")" ]] \
      || die "本地 $DOCS_BRANCH 与 $MAIN_REMOTE/$DOCS_BRANCH 不一致, 先手动处理再同步"
  else
    run git push -u "$MAIN_REMOTE" "$DOCS_BRANCH"
  fi
  [[ "$(git rev-parse "$MAIN_REMOTE/$DOCS_BRANCH")" == "$(git rev-parse "$MAIN_BRANCH")" ]] \
    && { log "$DOCS_BRANCH 已与 $MAIN_BRANCH 一致"; return; }

  local backup="${DOCS_BRANCH}-backup"
  run git branch -f "$backup" "$DOCS_BRANCH"
  BACKUP_BRANCH="$backup"
  local base unique
  base="$(git merge-base "$DOCS_BRANCH" "$MAIN_BRANCH")"
  unique="$(git rev-list --count "$base..$DOCS_BRANCH")"
  [[ "$unique" -eq 0 ]] && { log "$DOCS_BRANCH 无独有提交, 快进到 $MAIN_BRANCH"; run git reset --hard "$MAIN_BRANCH"; cleanup_backup; return; }

  if [[ "$SYNC_MODE" == "rebase" ]]; then
    log "$DOCS_BRANCH 有 $unique 个独有提交, [rebase] 重放到 $MAIN_BRANCH 之后(逐个保留, 历史重写, 需强推)"
    run git rebase "$MAIN_BRANCH"
    run git push --force-with-lease "$MAIN_REMOTE" "$DOCS_BRANCH"
    run git reset --hard "$MAIN_REMOTE/$DOCS_BRANCH"
  else
    log "$DOCS_BRANCH 有 $unique 个独有提交, [merge] 把 $MAIN_BRANCH 合并进来(原提交 SHA 不变, 不重写历史, 普通推送)"
    if git merge-base --is-ancestor "$MAIN_BRANCH" "$DOCS_BRANCH"; then
      log "$MAIN_BRANCH 已包含在 $DOCS_BRANCH 中, 无需合并"
    else
      run git merge "$MAIN_BRANCH" --no-edit -m "merge: 同步 $MAIN_BRANCH 到 $DOCS_BRANCH"
    fi
    run git push "$MAIN_REMOTE" "$DOCS_BRANCH"
  fi
  cleanup_backup
}

ensure_ignored() {   # $1=目录名(如 .codegraph / .progress); 必须已 cd 到 git 根
  local name="$1"
  local cur; cur="$(git branch --show-current)"
  if [[ "$cur" == "$MAIN_BRANCH" ]]; then
    git check-ignore -q "$name/" 2>/dev/null || \
      warn "$name/ 未被 gitignore 覆盖, 但当前分支是 $MAIN_BRANCH(reset --hard 会抹掉它): 请在 $DOCS_BRANCH 的 .gitignore 里加 $name/"
    return
  fi
  local -a paths=()
  while IFS= read -r p; do paths+=("$p"); done < <(find . -type d -name "$name" -not -path './.git/*' 2>/dev/null)
  (( ${#paths[@]} == 0 )) && paths=("$name")
  local p missing=0
  for p in "${paths[@]}"; do
    git check-ignore -q "$p/" 2>/dev/null || missing=1
  done
  (( missing == 0 )) && return 0
  p="${paths[0]}"
  if [[ ! -e "$p" ]]; then
    return
  fi
  printf -v append_line "\n%s/" "$name"
  printf '%s\n' "$append_line" >> "$PWD/.gitignore"
  warn "$name/ 未被 gitignore 覆盖, 已在 $cur 的 .gitignore 追加 $name/(未提交)"
}

finalize_codegraph() {   # 只从成功路径调用; 绝不影响脚本退出码
  [[ "$CODEGRAPH_INDEX" == "off" ]] && return
  local d
  for d in "${IGNORE_DIRS[@]}"; do
    ensure_ignored "$d"
  done
  if ! command -v codegraph >/dev/null 2>&1; then
    if [[ "$CODEGRAPH_INDEX" == "on" ]]; then die "CODEGRAPH_INDEX=on 但 PATH 上没有 codegraph"; fi
    return
  fi
  run codegraph status
  if [[ -d .codegraph ]]; then
    run codegraph sync
  else
    run codegraph init -y
  fi
}

main() {
  cd_to_git_root
  [[ -n "$(git branch --show-current)" ]] || die "detached HEAD, 先切到分支"
  ensure_upstream_remote
  trap restore_on_failure EXIT
  stash_workdir
  sync_main
  sync_work
  trap - EXIT
  restore_stash
  finalize_codegraph
  log "同步完成: $MAIN_BRANCH == 上游 $UPSTREAM_REMOTE/$MAIN_BRANCH, $DOCS_BRANCH 已对齐($SYNC_MODE)"
}

main "$@"