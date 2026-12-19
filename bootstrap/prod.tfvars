# Bootstrap import for the PROD account (221434544570).
#   AWS_PROFILE=agrovesto-prod terraform plan -state=prod.tfstate -var-file=prod.tfvars
account_id       = "221434544570"
environment      = "prod"
deploy_role_name = "agrovesto-prod-github-deploy"

# The same role performs remote plans on trusted branch pushes and applies
# inside the protected production GitHub Environment. PRs do not assume it.
github_sub_patterns = [
  "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/devops",
  "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/main",
  "repo:Agrovesto@101108012/infrastructure@1360104538:environment:production"
]
