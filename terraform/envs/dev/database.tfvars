instance_class        = "db.t4g.micro" # small
multi_az              = false          # single-AZ
backup_retention_days = 1              # 1-day backups
deletion_protection   = false
dr_replica            = null
# Open question: does "scales to zero at night" include the DB?
# If yes: EventBridge Scheduler stop/start (RDS auto-restarts after 7 days stopped).
