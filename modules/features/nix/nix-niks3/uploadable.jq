(.derivations // .) | to_entries[] | .value |
((.env // {}) + (.structuredAttrs // {})) as $a |
select(
  ($a.allowSubstitutes | . != false and . != "" and . != "0") and
  ($a.preferLocalBuild | . != true and . != "1") and
  (($a.outputHash // "") == "") and
  (($a.buildCommand // "") == "")
) |
.outputs[].path // empty |
if startswith("/nix/store/") then . else "/nix/store/" + . end
