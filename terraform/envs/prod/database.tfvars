instance_class        = "db.r6g.large"
multi_az              = true # Multi-AZ
backup_retention_days = 14   # 14-day backups
deletion_protection   = true # deletion protection

# DB replica in a second region for DR (region comes from the registry)
dr_replica = {
  instance_class = "db.r6g.large"
  # db_subnet_group_name = "omnichat-prod-dr"  # subnet group in the DR region's VPC (to confirm: do we build a DR VPC?)
}
