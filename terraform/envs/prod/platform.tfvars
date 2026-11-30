domain_name = "app.omnichat.example"

# WAF on the ALB
waf = {
  managed_rule_groups = ["AWSManagedRulesCommonRuleSet", "AWSManagedRulesKnownBadInputsRuleSet"]
  rate_limit_per_5min = 2000
}

# pagerduty_endpoint comes from a CI secret (TF_VAR_pagerduty_endpoint), never committed.
