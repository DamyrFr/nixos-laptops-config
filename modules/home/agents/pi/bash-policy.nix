# Bash permission policy for Pi, with its own tests.
# Returns `policy` (pattern -> verdict), `commandEffects` (declared readers) and `failures` (failed tests, empty when
# everything passes; asserted in ./default.nix).
{ lib }:

let
  # Bash commands denied by the agents' permission gate (pi).
  # Rules match the whole command string with `*` globs, last match wins.
  #
  # `denyVerbs` is expanded per tool into `*<tool>* <verb> *`, `*<tool>* <verb>`
  # and `*<tool>* <verb>-*`:
  #  - the leading `*` covers `rtk ` (added by `rtk rewrite`), env vars,
  #    `cd x &&`, `sudo`;
  #  - `*` after the tool covers flags before the verb (`kubectl -n x delete`);
  #  - the space before the verb makes it a whole word, so `--output` does not
  #    match `put` and `addresses` does not match `add`.
  denyVerbs =
    let
      terraformVerbs = [
        "apply" "destroy" "import" "taint" "untaint" "force-unlock"
        "state rm" "state mv" "state push"
      ];
    in
    {
      kubectl = [
        "create" "apply" "delete" "patch" "edit" "replace" "scale" "set"
        "label" "annotate" "taint" "cordon" "uncordon" "drain" "expose"
        "autoscale" "exec" "cp" "run" "debug" "attach" "port-forward"
        "rollout restart" "rollout undo" "rollout pause" "rollout resume"
        "config use-context" "config delete-context"
      ];
      helm = [ "install" "upgrade" "uninstall" "rollback" "delete" ];
      flux = [ "create" "delete" "suspend" "resume" "reconcile" "bootstrap" "uninstall" ];
      gcloud = [
        "create" "delete" "update" "set" "patch" "add" "remove" "deploy" "import"
        "undelete" "reset" "start" "stop" "restart" "promote" "rollback"
      ];
      aws = [
        "create" "delete" "put" "update" "modify" "terminate" "remove" "attach"
        "detach" "register" "deregister" "revoke" "authorize" "reboot"
        "run-instances" "stop-instances" "start-instances"
        "s3 rm" "s3 mv" "s3 cp" "s3 sync" "s3 rb"
      ];
      terraform = terraformVerbs;
      tofu = terraformVerbs;
      git = [ "reset --hard" "clean -f" "clean -fd" "clean -fdx" "clean -xdf" ];
      gh = [
        "pr merge" "repo delete" "repo archive" "release delete"
        "secret set" "secret delete" "variable set" "variable delete"
      ];
      npm = [ "publish" "unpublish" "deprecate" ];
      pnpm = [ "publish" ];
      docker = [
        "system prune" "volume prune" "image prune" "container prune"
        "builder prune" "volume rm"
      ];
    };

  # Patterns that do not fit the tool/verb shape.
  denyExtra =
    [
      # Passwordless sudo for wheel: agents never escalate.
      "sudo *"
      "* sudo *"
      "doas *"
      "* doas *"
      # History rewrites on shared remotes.
      "*git* push *--force*"
      "*git* push * -f"
      "*git* push * -f *"
      "*git* push -f*"
    ]
    ++ lib.concatMap
      (flags:
        lib.concatMap (target: [ "*rm ${flags} ${target}" "*rm ${flags} ${target} *" ])
          [ "/" "~" "~/" "$HOME" "$HOME/" "\${HOME}" ])
      [ "-rf" "-fr" "-Rf" "-rF" ];

  denyCmds =
    lib.concatLists (
      lib.mapAttrsToList
        (tool: verbs:
          lib.concatMap (v: [ "*${tool}* ${v} *" "*${tool}* ${v}" "*${tool}* ${v}-*" ]) verbs)
        denyVerbs
    )
    ++ denyExtra;

  # Read-only commands, allowed without a prompt. Each entry is expanded into
  # `<cmd>` and `<cmd> *`, with and without rtk. Commands are matched one by
  # one (the gate splits chains and substitutions), and the `path` and
  # `external_directory` rules still apply to the files they name.
  # Only list verbs that cannot mutate with extra arguments (hence no
  # `git branch *`, `git tag *`, `gh api`, `find`, `sort`).
  readCmds =
    map (v: "git ${v}") [
      "status" "log" "show" "diff" "blame" "grep" "shortlog" "describe"
      "ls-files" "ls-tree" "ls-remote" "cat-file" "rev-parse" "rev-list"
      "merge-base" "name-rev" "for-each-ref" "show-ref" "diff-tree"
      "diff-index" "diff-files" "check-ignore" "count-objects" "reflog show"
      "stash list" "stash show" "worktree list" "remote get-url"
      "remote show" "config --get" "config get" "config --list"
    ]
    ++ map (v: "gh ${v}") [
      "pr view" "pr list" "pr diff" "pr checks" "pr status"
      "issue view" "issue list" "issue status" "repo view" "repo list"
      "release view" "release list" "run view" "run list"
      "workflow view" "workflow list" "search"
    ]
    ++ [ "cat" "head" "tail" "ls" "wc" "grep" "rg" "stat" "pwd" "cd" ];

  # Same, but only with these exact arguments: anything more could mutate.
  readExact = map (v: "git ${v}") [
    "branch" "branch -a" "branch -r" "branch -v" "branch -vv" "branch -av"
    "branch --show-current" "remote" "remote -v" "tag" "tag --list" "reflog"
  ];

  # Options that make a read command write a file or run a program, and
  # spellings that could hide them, go back to "ask". `<cmd>* ...` sorts after
  # `<cmd> *` (space < "*"), so these win.
  readGuards = [
    " --ou*" # git --output
    " --ext*" # git --ext-diff
    " --op*" # git grep --open-files-in-pager
    " --up*" # git ls-remote --upload-pack
    " --exec*"
    " --pre*" # rg --pre
    " --hostname-bin*" # rg
    " \"-*" " '-*" " -\"*" " -'*" " --\"*" " --'*" "\\*" "$*" "`*"
  ];

  withRtk = cmds: cmds ++ map (c: "rtk ${c}") cmds;

  # The read subcommands above, declared as readers: without it the plugin
  # treats the paths they name as possible writes, and `path_write` asks.
  # `cat`, `rg`, etc. are built in, except behind rtk.
  commandEffects =
    let
      declare = cmd:
        let words = lib.splitString " " cmd; in
        lib.setAttrByPath
          ([ (lib.head words) ]
            ++ lib.concatMap (w: [ "subcommands" w ]) (lib.tail words)
            ++ [ "effects" ])
          [ "read" ];
      # Subcommands only: no bare commands, no options.
      declarable = lib.filter (c: lib.hasInfix " " c && !lib.hasInfix " -" c) (withRtk readCmds);
      unlessOption = [ "--output" ];
    in
    lib.foldl' lib.recursiveUpdate
      {
        git = { inherit unlessOption; };
        rtk = { inherit unlessOption; };
      }
      (map declare declarable);

  # Shared bash gate: ask by default, deny the list above, allow reads. Nix
  # sorts keys and "*" sorts first, so the fallback comes first, then the deny
  # rules (all start with "*" except sudo/doas), then the read rules.
  bashPolicy =
    { "*" = "ask"; }
    // lib.genAttrs denyCmds (_: "deny")
    // lib.genAttrs (withRtk (readExact ++ readCmds ++ map (c: "${c} *") readCmds)) (_: "allow")
    // lib.genAttrs
      (lib.concatMap (c: map (g: "${c}*${g}") readGuards) (withRtk readCmds)
        ++ withRtk [ "git grep* -*O*" ])
      (_: "ask");

  # Evaluate a command against bashPolicy like Pi does: split the chain, then
  # for each command glob on its whole string, last match in key order wins; the
  # most restrictive verdict decides. Used by the tests below.
  globToRegex = glob: lib.concatMapStringsSep ".*" lib.escapeRegex (lib.splitString "*" glob);
  singleVerdict = cmd:
    lib.foldl'
      (acc: pat: if builtins.match (globToRegex pat) cmd != null then bashPolicy.${pat} else acc)
      "none"
      (builtins.attrNames bashPolicy);
  bashVerdict = cmd:
    let
      verdicts = map (c: singleVerdict (lib.trim c))
        (lib.filter builtins.isString (builtins.split "&&|[|][|]|;|[|]" cmd));
    in
    lib.findFirst (v: lib.elem v verdicts) "none" [ "deny" "ask" "allow" ];

  bashPolicyTests = {
    allow = [
      "git status"
      "rtk git status"
      "git log --oneline -5"
      "git diff HEAD~1 -- flake.nix"
      "git grep -n foo"
      "git branch -a"
      "git ls-remote origin"
      "gh pr view 12"
      "cat flake.nix"
      "rg foo modules"
    ];
    ask = [
      "git branch -D main"
      "git tag v1"
      "git commit -m x"
      "git diff --output=x"
      "git diff \"--output=x\""
      "git ls-remote --upload-pack=x origin"
      "rtk git ls-remote --upload-p=x origin"
      "git grep -Osh foo"
      "git grep -nOsh foo"
      "git -c core.pager=x log"
      "git log $X"
      "rg --pre sh foo"
      "gh api repos/x/y"
      "git push origin main"
      "kubectl get pods -A"
      "rtk kubectl get pods"
      "kubectl -n prod logs deploy/api"
      "helm list -A"
      "helm list --uninstalled"
      "flux get kustomizations"
      "terraform plan"
      "rtk terraform plan"
      "aws ec2 describe-instances --output json"
      "rtk aws sts get-caller-identity --output json"
      "aws s3 ls s3://bucket --output text"
      "gcloud compute addresses list"
      "gcloud container clusters list --format=json"
      "rm -rf build"
      "rm -rf /tmp/x"
      "nix flake check"
    ];
    deny = [
      "kubectl apply -f x.yaml"
      "rtk kubectl apply -f x.yaml"
      "kubectl -n prod delete pod x"
      "kubectl --context prod apply -f x"
      "KUBECONFIG=~/.kube/prod kubectl delete ns x"
      "kubectl rollout restart deploy/api"
      "helm -n prod uninstall x"
      "rtk helm upgrade --install x ./chart"
      "flux reconcile ks apps"
      "cd infra && terraform apply"
      "terraform -chdir=infra apply -auto-approve"
      "rtk terraform destroy"
      "tofu state rm aws_s3_bucket.x"
      "aws s3 rm s3://bucket/key"
      "aws ec2 terminate-instances --instance-ids i-1"
      "rtk aws s3api put-object --bucket b --key k"
      "gcloud compute instances delete vm-1"
      "gcloud projects add-iam-policy-binding p --member x"
      "sudo nixos-rebuild switch"
      "ls && sudo rm x"
      "git push --force origin main"
      "git push origin main --force-with-lease"
      "rtk git push -f"
      "git reset --hard HEAD~1"
      "rm -rf ~"
      "rm -rf /"
      "rm -fr $HOME/"
      "gh pr merge 12 --squash"
      "npm publish"
      "docker system prune -af"
    ];
  };

  bashPolicyFailures = lib.concatLists (
    lib.mapAttrsToList
      (expect: cmds:
        map (c: "${expect} expected, got ${bashVerdict c}: ${c}")
          (lib.filter (c: bashVerdict c != expect) cmds))
      bashPolicyTests
  );
in
{
  inherit commandEffects;
  policy = bashPolicy;
  failures = bashPolicyFailures;
}
