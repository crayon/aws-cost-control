# Migrating from the previous CloudFormation setup

For customers who onboarded with the earlier CloudFormation template. The Terraform module replaces it. Both setups can run side by side, so you deploy the new one first and remove the old one only after SoftwareOne confirms that CCC reads from the new setup. There is no gap in data collection.

## What changes

| | Previous CloudFormation setup | This module |
|---|---|---|
| Role CCC assumes | A role with the AWS managed policies `ReadOnlyAccess` and `SecurityAudit` | `SoftwareOneFinOpsConnector`, read-only, exactly the billing and recommendation reads CCC uses |
| Bucket | Created by the stack, or an existing bucket of yours | Always its own bucket, `swo-ccc-<management account ID>` |
| Cost reports | One legacy CUR report | Legacy CUR (`cur/ccc-cur-legacy/`), CUR 2.0 (`cur2/ccc-cur2/`) and Cost Optimization Hub (`coh/ccc-coh/`) |
| Member accounts | Optional StackSet with a read-only role in every member account | Separate opt-in add-on, scoped to the reads CCC needs (not released yet) |
| Trusted principal | `arn:aws:iam::084528496314:role/GetCostFromExternalAccount-role-l9sq95cg` | Unchanged |

The names do not overlap, so deploying the module does not touch the previous stack.

If your previous setup used an existing bucket of yours, the module still creates its own bucket. The CCC pipelines need the data in the module's layout, and a second bucket costs little.

## Step 1 — Find the previous stack

Sign in to the management account (see [DEPLOYMENT.md, Step 1](DEPLOYMENT.md#step-1--prepare-your-machine)). List the roles CCC can assume; one of them is the previous setup's role:

```bash
aws iam list-roles \
  --query "Roles[?contains(to_string(AssumeRolePolicyDocument), 'GetCostFromExternalAccount-role-l9sq95cg')].RoleName" \
  --output text
```

Find the stack that owns it (replace `<role>`; the loop checks every region):

```bash
ROLE=<role>
for r in $(aws ec2 describe-regions --query 'Regions[].RegionName' --output text); do
  aws cloudformation describe-stack-resources --region "$r" --physical-resource-id "$ROLE" \
    --query 'StackResources[0].StackName' --output text 2>/dev/null | sed "s/^/$r  /"
done
```

Note the region and stack name it prints, and check what the stack contains:

```bash
aws cloudformation describe-stack-resources --region <region> --stack-name <stack> \
  --query 'StackResources[].[ResourceType,PhysicalResourceId]' --output table
```

If the role is not part of any stack, it was created by hand; remove it yourself in Step 5.

## Step 2 — Deploy the module

Follow the [deployment tutorial](DEPLOYMENT.md) from Step 1 to Step 7. Rightsizing recommendations (Step 2.1) are usually already enabled from the previous setup; the check in Step 2.1 confirms it.

## Step 3 — Wait for SoftwareOne's confirmation

After the first delivery (within 24 hours), SoftwareOne switches your account to the new bucket and role and confirms that CCC reads from them. Until then, keep the previous stack.

## Step 4 — Member accounts (only if the stack contains a StackSet)

If Step 1 listed an `AWS::CloudFormation::StackSet`, the previous setup also gives CCC access to your member accounts. Removing the stack removes that access. The member-account add-on that replaces it is not released yet. If you rely on the unused-resource reports, keep the previous stack until SoftwareOne releases the add-on and confirms it; otherwise accept that those reports stop.

## Step 5 — Remove the previous stack

```bash
aws cloudformation delete-stack --region <region> --stack-name <stack>
aws cloudformation wait stack-delete-complete --region <region> --stack-name <stack>
```

This removes the previous role, its StackSet and member-account roles, its legacy CUR report and the helper Lambda function. It keeps the previous bucket and its report history (the template retains the bucket on deletion). CCC no longer has access to it: keep it for your own records, or empty and delete it.

## Step 6 — Check

```bash
aws iam list-roles \
  --query "Roles[?contains(to_string(AssumeRolePolicyDocument), 'GetCostFromExternalAccount-role-l9sq95cg')].RoleName" \
  --output text
```

Only `SoftwareOneFinOpsConnector` should remain.
