# Checked against every plan by conftest:
#   terraform show -json plan.tfplan > plan.json
#   conftest test plan.json --policy policy/
package main

import rego.v1

env := input.variables.env.value

# A prod database is never deleted or replaced by CI. If it really must be,
# a human does it on purpose, outside the pipeline.
deny contains msg if {
	env == "prod"
	some rc in input.resource_changes
	rc.type in {"aws_db_instance", "aws_rds_cluster", "aws_s3_bucket"}
	"delete" in rc.change.actions
	msg := sprintf("%s would be deleted or replaced in prod", [rc.address])
}

# Deletion protection can't quietly be turned off in prod.
deny contains msg if {
	env == "prod"
	some rc in input.resource_changes
	rc.type == "aws_db_instance"
	rc.change.after.deletion_protection == false
	msg := sprintf("%s: deletion_protection must stay on in prod", [rc.address])
}

# Nothing opens a security group to the internet except on 80/443.
deny contains msg if {
	some rc in input.resource_changes
	rc.type == "aws_vpc_security_group_ingress_rule"
	rc.change.after.cidr_ipv4 == "0.0.0.0/0"
	not rc.change.after.from_port in {80, 443}
	msg := sprintf("%s opens port %v to the internet", [rc.address, rc.change.after.from_port])
}

# Big blast radius gets a warning in the PR (doesn't block).
warn contains msg if {
	deletes := [rc | some rc in input.resource_changes; "delete" in rc.change.actions]
	count(deletes) > 10
	msg := sprintf("this plan deletes %d resources", [count(deletes)])
}
