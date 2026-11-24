# Bash permission policy for Pi, with its own tests.
# Returns `policy` (pattern -> verdict) and `failures` (failed tests, empty when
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

  # Shared bash gate: ask by default, deny the list above. Nix sorts keys and
  # "*" sorts first, so the fallback always comes before the deny rules.
  bashPolicy = { "*" = "ask"; } // lib.genAttrs denyCmds (_: "deny");

  # Evaluate a command against bashPolicy like Pi does (glob, whole
  # string, last match in key order wins). Used by the assertions below.
  globToRegex = glob: lib.concatMapStringsSep ".*" lib.escapeRegex (lib.splitString "*" glob);
  bashVerdict = cmd:
    lib.foldl'
      (acc: pat: if builtins.match (globToRegex pat) cmd != null then bashPolicy.${pat} else acc)
      "none"
      (builtins.attrNames bashPolicy);

  bashPolicyTests = {
    ask = [
      "git status"
      "rtk git status"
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
  policy = bashPolicy;
  failures = bashPolicyFailures;
}
