# Bootstrap import for the PROD account (221434544570).
#   AWS_PROFILE=agrovesto-prod terraform plan -state=prod.tfstate -var-file=prod.tfvars
account_id           = "221434544570"
deploy_role_name     = "agrovesto-prod-github-deploy" # created by this module
import_deploy_policy = true

# PR plans use this read-only role; main pushes use the deploy role only for apply.
plan_role_name = "agrovesto-prod-github-plan"
plan_github_sub_patterns = [
  "repo:Agrovesto@101108012/infrastructure@1360104538:pull_request",
  "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/devops",
  "repo:Agrovesto@101108012/infrastructure@1360104538:ref:refs/heads/main"
]
state_object_key = "prod/bootstrap.tfstate"
plan_s3_object_arns = [
  "arn:aws:s3:::agrovesto-prod-config-221434544570/*"
]
plan_ssm_parameter_arns = [
  "arn:aws:ssm:eu-west-1:221434544570:parameter/agrovesto-prod/*"
]
