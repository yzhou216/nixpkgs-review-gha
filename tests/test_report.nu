# Stub tests of review/report.nu from the main branch.  A fake gh on PATH
# serves fixed pull request bodies and records comments, so nothing reaches
# GitHub.  Run from this branch with the main checkout as the argument:
#
#   nu tests/test_report.nu /path/to/main

def main [main_dir: path] {
  let script = $main_dir | path join review report.nu | path expand
  let tmp = mktemp -d
  let fake = $tmp | path join bin
  mkdir $fake
  # Fake gh: `api` prints the bodies file, or fails when the fail marker exists
  # (as GitHub would); `pr comment` appends the comment to posted.log
  [
    "#!/bin/sh"
    "case \"$1\" in"
    "  api) [ -e \"$FAKE/fail\" ] && exit 1"
    "       case \"$3\" in"
    "         */comments) cat \"$FAKE/comments.txt\" ;;"
    "         */reviews) cat \"$FAKE/reviews.txt\" ;;"
    "         *) cat \"$FAKE/body.txt\" ;;"
    "       esac ;;"
    "  pr) echo posted >> \"$FAKE/posted.log\" ;;"
    "esac"
  ] | str join "\n" | save -f ($fake | path join gh)
  chmod +x ($fake | path join gh)

  # Layout of r-ryantm's own nixpkgs-review result, as on NixOS/nixpkgs#595511
  let ryantm = "### `x86_64-linux`
<details>
  <summary>:x: 1 package failed to build:</summary>
  <ul>
    <li>tests.home-assistant-components.huawei_lte</li>
  </ul>
</details>
<details>
  <summary>:white_check_mark: 2 packages built:</summary>
  <ul>
    <li>python314Packages.huawei-lte-api</li>
  </ul>
</details>"

  let pkg = {|name, aliases = []| { name: $name, aliases: $aliases } }
  let report = {|system, failed|
    {
      system: $system
      nixConfig: { sandbox: true }
      fetchCmd: ""
      result: {
        blacklisted: [], broken: [], built: [(do $pkg python314Packages.huawei-lte-api)]
        failed: $failed, non_existent: [], tests: [], still_failing: [], unsupported: []
      }
    }
  }
  let known_pkg = do $pkg tests.home-assistant-components.huawei_lte
  let new_pkg = do $pkg python313Packages.huawei-lte-api

  let run = {|case|
    let dir = $tmp | path join $case.name
    mkdir $dir
    rm -f ($fake | path join posted.log) ($fake | path join fail)
    if ($case.fail? | default false) { touch ($fake | path join fail) }
    $case.body | save -f ($fake | path join body.txt)
    ($case.comments? | default "") | save -f ($fake | path join comments.txt)
    "" | save -f ($fake | path join reviews.txt)
    $case.reports | each {|r| $r | to json | save -f ($dir | path join $"report_($r.system).json") }
    let inputs = {
      pr: "595511", post-result: ($case.post | into string)
      post-result-on-failure: ($case.on_failure | into string)
      on-success: nothing, x86_64-linux: "true", aarch64-linux: "true", riscv64-linux: "false"
      allow-unfree: "false", allow-insecure: "false", tests: "false", push-to-cache: "false"
      upterm: "false"
    }
    let env_vars = {
      PATH: $"($fake):($env.PATH | str join ':')"
      FAKE: $fake
      GH_TOKEN: "fake"
      INPUTS: ($inputs | to json)
      PR_JSON: ({ head: { sha: "h" }, base: { sha: "b", ref: master }, merge_commit_sha: "m" } | to json)
      REPO: fork, RUN_ID: "1", RUN_ATTEMPT: "1", SHA: "0000000"
      GITHUB_STEP_SUMMARY: ($dir | path join summary.md)
    }
    let out = with-env $env_vars { cd $dir; ^$nu.current-exe $script | complete }
    let posted = ($fake | path join posted.log) | path exists
    let errors = $out.stdout | lines | where { str starts-with "::error" } | each { str replace -r '^::error[^:]*::' '' }
    let got = { exit: $out.exit_code, posted: $posted, errors: $errors }
    let want = $case.want
    if $got == $want {
      print $"ok   ($case.name)"
      true
    } else {
      print $"FAIL ($case.name)\n  want ($want | to nuon)\n  got  ($got | to nuon)\n($out.stderr)"
      false
    }
  }

  let both = [(do $report x86_64-linux [$known_pkg]) (do $report aarch64-linux [$known_pkg])]
  let cases = [
    {
      name: "follow-up, failure already in r-ryantm report"
      body: $ryantm, post: true, on_failure: true
      reports: [(do $report aarch64-linux [$known_pkg])]
      want: { exit: 0, posted: false, errors: [] }
    }
    {
      name: "follow-up, new failure"
      body: $ryantm, post: true, on_failure: true
      reports: [(do $report aarch64-linux [$known_pkg $new_pkg])]
      want: { exit: 0, posted: true, errors: [] }
    }
    {
      name: "follow-up, failure in an earlier result comment"
      body: "", comments: ($ryantm | str replace "huawei_lte" "huawei_lte\n    <li>python313Packages.huawei-lte-api"), post: true, on_failure: true
      reports: [(do $report aarch64-linux [$new_pkg])]
      want: { exit: 0, posted: false, errors: [] }
    }
    {
      name: "follow-up, alias already listed"
      body: ($ryantm | str replace "huawei_lte" "huawei_lte_alias"), post: true, on_failure: true
      reports: [(do $report aarch64-linux [(do $pkg other [tests.home-assistant-components.huawei_lte_alias])])]
      want: { exit: 0, posted: false, errors: [] }
    }
    {
      name: "follow-up, GitHub unreadable"
      body: $ryantm, fail: true, post: true, on_failure: true
      reports: [(do $report aarch64-linux [$new_pkg])]
      want: { exit: 1, posted: false, errors: ["could not read the pull request to compare failures, so nothing was posted"] }
    }
    {
      name: "follow-up, success"
      body: $ryantm, post: true, on_failure: true
      reports: [(do $report aarch64-linux [])]
      want: { exit: 0, posted: false, errors: [] }
    }
    {
      name: "silent, only known failures"
      body: $ryantm, post: false, on_failure: true, reports: $both
      want: { exit: 1, posted: false, errors: ["known failures on x86_64-linux" "known failures on aarch64-linux"] }
    }
    {
      name: "silent, new failure on one system"
      body: $ryantm, post: false, on_failure: true
      reports: [(do $report x86_64-linux [$known_pkg]) (do $report aarch64-linux [$new_pkg])]
      want: { exit: 1, posted: false, errors: ["failed on aarch64-linux" "known failures on x86_64-linux"] }
    }
    {
      name: "silent, r-ryantm report without failures"
      body: ($ryantm | str replace -r '(?s)<details>.*?failed to build.*?</details>' ''), post: false, on_failure: true, reports: $both
      want: { exit: 1, posted: false, errors: ["failed on x86_64-linux" "failed on aarch64-linux"] }
    }
    {
      name: "silent, GitHub unreadable"
      body: $ryantm, fail: true, post: false, on_failure: true, reports: $both
      want: {
        exit: 1, posted: false
        errors: ["could not read the pull request to compare failures, so nothing was posted" "failed on x86_64-linux" "failed on aarch64-linux"]
      }
    }
    {
      name: "manual post, known failure"
      body: $ryantm, post: true, on_failure: false, reports: $both
      want: { exit: 0, posted: true, errors: [] }
    }
  ]

  let results = $cases | each {|case| do $run $case }
  rm -rf $tmp
  if not ($results | all { $in }) { exit 1 }
}
