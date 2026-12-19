if [[ "$GITHUB_EVENT_NAME" != workflow_dispatch ||
      "$GITHUB_WORKFLOW_REF" != "$workflow" ]]; then
  echo "只接受指定工作流从 main 手动触发的构建" >&2
  exit 1
fi
