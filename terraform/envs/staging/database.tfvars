instance_class        = "db.t4g.medium" # smaller than prod
multi_az              = false           # single-AZ
backup_retention_days = 7               # assumption, not in the table
deletion_protection   = true            # assumption: staging data is annoying to rebuild
dr_replica            = null
