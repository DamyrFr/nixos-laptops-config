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

  # Read-only commands, declared as readers for commandEffects below so the
  # path rules treat the files they name as reads. Each entry is expanded with
  # and without rtk; `cat`, `rg`, etc. are built in, except behind rtk.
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

  withRtk = cmds: cmds ++ map (c: "rtk ${c}") cmds;

  # The read subcommands above, declared as readers: without it the plugin
  # treats the paths they name as possible writes, and the secret-path denies
  # would have to be repeated on the write surface too.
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

  # Shared bash gate: allow by default (basic actions need no validation;
  # nono confines pi-box), then the deny list above, then the push ask. Nix
  # sorts keys and "*" sorts first, so the fallback comes first.
  #
  # `git push` must stay an ask so ./box-authorizer.ts is consulted: it denies
  # pushes inside pi-box via no-push.mjs, while plain pi still prompts. The
  # pattern is spelled so it sorts BEFORE the force-push denies ("*git* push
  # *--force*" etc.), letting a forced push be denied instead of asked.
  askCmds = [ "*git *push*" ];

  bashPolicy =
    { "*" = "allow"; }
    // lib.genAttrs denyCmds (_: "deny")
    // lib.genAttrs askCmds (_: "ask");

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
      # Formerly ask; now allowed (nono is the boundary in pi-box).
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
    # Push stays an ask so pi-box's authorizer can deny it (no-push.mjs).
    ask = [
      "git push origin main"
      "rtk git push"
      "git -C repo push origin HEAD"
      "cd repo && git push"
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
