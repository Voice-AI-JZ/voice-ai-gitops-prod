# Voice AI — GitOps, production

Desired state of production, in its own repository so that no non-production credential (build workflow, GitOps
bot, non-prod Argo CD) can write it. Argo CD on the production EKS cluster syncs `environments/production/chart` of
`main` (automated sync and self-heal; pruning only by an operator).

| Repository | Role |
|---|---|
| [voice-ai-application](https://github.com/Voice-AI-JZ/voice-ai-application) | application, Helm chart, CI and release, **operator documentation** |
| [voice-ai-infrastructure](https://github.com/Voice-AI-JZ/voice-ai-infrastructure) | AWS infrastructure (Terraform), including Argo CD |
| [voice-ai-gitops-nonprod](https://github.com/Voice-AI-JZ/voice-ai-gitops-nonprod) | dev, qa, staging (where releases are verified before they come here) |
| **voice-ai-gitops-prod** (this one) | production |

Setup and the whole flow: [setup guide](https://github.com/Voice-AI-JZ/voice-ai-application/blob/main/docs/aws/setup-guide.md)
(section 9), [CI/CD](https://github.com/Voice-AI-JZ/voice-ai-application/blob/main/docs/aws/ci-cd.md).

Layout and tooling are the same as the non-prod repository (`releases/`, `environments/production/`,
`verifications/`, `bootstrap/`, `scripts/releasectl.py`, `scripts/verification.py`, `scripts/validate.sh`).

## Promotion to production
Actions → **promote-production** with the release id (and a change reference):
1. *prepare* (no AWS access): proves the release is verified in staging — a successful `argocd/voiceai-staging`
   status on the non-prod GitOps commit that deployed it — and takes the non-prod release record along.
2. *promote* (GitHub environment `production`: required reviewers, `main` only): assumes the production
   image-promotion role (OIDC), copies the backend and frontend images **by digest** from non-prod ECR into production
   ECR with crane, fails on any digest mismatch, imports the release with production repositories, and opens a pull
   request.
3. A CODEOWNERS review merges the pull request; Argo CD deploys it; *deployment-status* waits for
   `argocd/voiceai-production` on the merge commit.

Rollback: the same workflow with *rollback*: only to a release that was verified in production before.

## Setup (once)
1. Protect `main`: pull requests only, 1+ CODEOWNERS approval, required check *validate*, no bypass for bots, no
   force pushes ([github.md](https://github.com/Voice-AI-JZ/voice-ai-application/blob/main/docs/aws/github.md); a single
   maintainer needs the *For pull requests only* admin bypass, setup guide 4.5).
2. Environment `production`: required reviewers (public repositories, or GitHub Enterprise for private ones),
   deployment branch `main`; variables `AWS_ACCOUNT_ID`, `AWS_REGION`, `AWS_PROMOTION_ROLE_ARN`,
   `ECR_BACKEND_REPOSITORY`, `ECR_FRONTEND_REPOSITORY`, `NONPROD_AWS_ACCOUNT_ID`, `PRODUCTION_BOT_APP_ID`;
   secret `PRODUCTION_BOT_PRIVATE_KEY`. Environment `production-read`: `PRODUCTION_BOT_APP_ID`,
   `PRODUCTION_BOT_PRIVATE_KEY`. Repository variables `NONPROD_GITOPS_REPOSITORY` (owner/name) and
   `NONPROD_GITOPS_REPOSITORY_NAME`.
3. On the production admin host: `bootstrap/apply.sh` (again whenever a `bootstrap/*.yaml` file changes;
   `bootstrap/applications/` is synced by the root Application).
