# stacks/ecr: internal account only. One repo per service, pullable by every
# spoke in the registry. A new env gets pull access just by being in the registry.

variable "repositories" {
  type = list(string)
}

module "repo" {
  source   = "../../modules/ecr-repository"
  for_each = toset(var.repositories)

  name             = each.key
  pull_account_ids = [for e in values(module.registry.spokes) : e.account_id]
}

output "repository_urls" {
  value = { for name, r in module.repo : name => r.repository_url }
}
