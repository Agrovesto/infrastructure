# Slack alerts for DEV and PROD

This repository uses **Amazon Q Developer in chat applications** (formerly AWS Chatbot) to forward the existing Amazon SNS alerts to Slack. It does not introduce a Slack webhook secret, a new notification pipeline, or additional EC2 processes.

## What is routed

| Environment | AWS account | Existing SNS topic | Terraform root |
| --- | --- | --- | --- |
| DEV | `353833416626` | `agrovesto-dev-alerts` | `dev/` |
| PROD | `221434544570` | `agrovesto-prod-alerts` | `prod/` |

The PROD SNS topic already receives CloudWatch alarm notifications and the production monitoring stack's Alertmanager notifications. DEV's topic already receives EC2 alarms and the DEV host's Prometheus/Alertmanager notifications. Existing email subscriptions are retained.

## Required Slack setup

The Slack workspace must authorize Amazon Q Developer in chat applications separately for each AWS account:

1. Open the [Amazon Q Developer in chat applications console](https://console.aws.amazon.com/chatbot/) in the DEV account, choose Slack, and authorize the target Slack workspace.
2. Repeat the authorization in the PROD account.
3. Create or choose the channels for alerts and invite the app in each channel using `/invite @Amazon Q`.
4. Copy the Slack workspace ID (team ID, commonly starts with `T`) and each channel ID (commonly starts with `C`) from Slack/Amazon Q Developer in chat applications.

AWS's official guide explains workspace authorization, adding the app to the channel, and associating SNS topics: [Get started with Slack](https://docs.aws.amazon.com/chatbot/latest/adminguide/slack-setup.html).

## Terraform inputs

Fill these non-secret values in the appropriate committed tfvars file or supply them as Terraform variables:

- `slack_workspace_id`: the authorized Slack workspace/team ID.
- `slack_alerts_channel_id`: the channel ID for that environment.

Set them in both `dev/terraform.auto.tfvars` and `prod/terraform.auto.tfvars`. The workspace ID can be the same in both roots; channel IDs may be different or the same if one channel is intended to receive both environments.

When both values are empty (the default), the Slack IAM role and channel configuration are not created and the SNS topic remains email-only. Terraform validation rejects supplying only one of the two values.

## Permissions and security

- The Amazon Q Developer channel assumes a dedicated per-account IAM role trusted only by `chatbot.amazonaws.com`.
- That role has `CloudWatchReadOnlyAccess`, used to enrich CloudWatch alarm messages with metric context.
- The channel guardrail is explicitly set to AWS `ReadOnlyAccess`; the channel does not receive the default AdministratorAccess guardrail.
- No Slack webhook, bot token, signing secret, or credential is stored in Terraform state.
- The existing SNS topic and its email subscriptions are not replaced.

AWS documents the role permissions and read-only notification model here: [IAM policies for Amazon Q Developer in chat applications](https://docs.aws.amazon.com/chatbot/latest/adminguide/chatbot-iam-policies.html).

## Validation

Run the usual DEV and PROD Terraform CI. After the workspace is authorized and IDs are set, apply DEV and PROD separately. Then publish a test message to each SNS alerts topic and confirm it arrives in the matching Slack channel. The Amazon Q Developer console also provides a test-message action.
