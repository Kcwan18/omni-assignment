# modules/registry — org-wide facts in ONE place. No resources, only data.
# Every stack reads this instead of hard-coding account IDs or CIDRs.
# Adding an environment starts with adding one entry here.

locals {
  primary_region = "ap-east-1" 
  dr_region      = "ap-southeast-1" 

  environments = {
    internal = { account_id = "111111111111", vpc_cidr = "10.0.0.0/16", is_hub = true }
    dev      = { account_id = "222222222222", vpc_cidr = "10.10.0.0/16", is_hub = false }
    staging  = { account_id = "333333333333", vpc_cidr = "10.20.0.0/16", is_hub = false }
    prod     = { account_id = "444444444444", vpc_cidr = "10.30.0.0/16", is_hub = false }
    # perf   = { account_id = "555555555555", vpc_cidr = "10.40.0.0/16", is_hub = false }  <- new env = one line
  }

  spokes = { for name, e in local.environments : name => e if !e.is_hub }
  hub    = local.environments["internal"]
}

output "primary_region" { value = local.primary_region }
output "dr_region" { value = local.dr_region }
output "environments" { value = local.environments }
output "spokes" { value = local.spokes }
output "hub" { value = local.hub }
