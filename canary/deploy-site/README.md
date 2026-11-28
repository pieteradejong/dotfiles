# deploy canary

A throwaway site that dotfiles' `scripts/deploy-canary.sh` deploys every week with `deploy`, to
prove the pipeline for real: a good commit reaches production, a commit that is red in CI is held
by Vercel's Deployment Checks, and a fix makes production green again. Decision D103 in
`pieteradejong/dotfiles` `docs/design-decisions.md`.

The source lives in dotfiles `canary/deploy-site/`; this repo is overwritten from it on every run.
Don't edit it here.
