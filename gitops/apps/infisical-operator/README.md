# Infisical Secrets Operator

Deploys the [Infisical Secrets Operator](https://infisical.com/docs/integrations/platforms/kubernetes) (Helm chart `infisical/secrets-operator`) as the single mechanism that syncs secrets from Infisical (`prod` environment, project `59f7eabf-94e5-49d0-85ed-975dfdf27f11`) into Kubernetes `Secret` resources. It is the single mechanism for supplying secrets to workloads in this repo — no SealedSecrets, SOPS/age, or ArgoCD Vault Plugin remain.

This directory only sets up the operator and its connection/auth. Per-secret sync definitions (`InfisicalSecret` / `InfisicalStaticSecret`) live alongside the consuming application.

## Resources

- `secrets-operator` (Helm dependency) — the operator controller + CRDs (`InfisicalConnection`, `InfisicalAuth`, `InfisicalSecret`, `InfisicalStaticSecret`, `InfisicalPushSecret`, `InfisicalDynamicSecret`, `ClusterGenerator`).
- `InfisicalConnection/infisical` — points at Infisical Cloud (`https://app.infisical.com`; the operator appends `/api/v4/...` itself, so the address must NOT include an `/api` suffix or the v4 API returns 404).
- `InfisicalAuth/infisical-machine-identity` — Universal Auth, reading `clientId`/`clientSecret` from the `infisical-machine-identity` Secret described below.

## Sync direction

Only pull-based CRDs (`InfisicalSecret` / `InfisicalStaticSecret`) are used anywhere in this repo. `InfisicalPushSecret` (cluster → Infisical) is intentionally never created, so the sync direction stays one-way: Infisical is always the source of truth.

## Bootstrap: machine identity secret (manual, not GitOps-managed)

The operator's own credentials cannot come from itself, so they are seeded manually once per cluster and never committed to git.

1. Reuse the existing Universal Auth machine identity credentials already used by the Infisical CLI (`~/.config/infisical/universal-auth.env` on the operator's workstation, `INFISICAL_UNIVERSAL_AUTH_CLIENT_ID` / `INFISICAL_UNIVERSAL_AUTH_CLIENT_SECRET`).
2. After this Application has synced once (namespace `infisical-operator` exists), create the secret directly with `kubectl` — do not write the values to a file, and avoid echoing them to a shared terminal:

   ```bash
   set -a; source ~/.config/infisical/universal-auth.env; set +a
   kubectl create secret generic infisical-machine-identity \
     --namespace infisical-operator \
     --from-literal=clientId="$INFISICAL_UNIVERSAL_AUTH_CLIENT_ID" \
     --from-literal=clientSecret="$INFISICAL_UNIVERSAL_AUTH_CLIENT_SECRET"
   set +a; unset INFISICAL_UNIVERSAL_AUTH_CLIENT_ID INFISICAL_UNIVERSAL_AUTH_CLIENT_SECRET
   ```

3. Confirm the `InfisicalAuth` resource reports Ready:

   ```bash
   kubectl get infisicalauth -n infisical-operator infisical-machine-identity -o jsonpath='{.status.conditions}'
   ```

### Re-bootstrap after a cluster rebuild

The Secret is not stored anywhere in git or in a backup by design (Requirement 7.5: no file in either repo may hold secret values). After rebuilding the cluster, redo the two steps above — the client ID/secret pair itself is unaffected by cluster rebuilds since it's an Infisical-side machine identity, not cluster-issued.
