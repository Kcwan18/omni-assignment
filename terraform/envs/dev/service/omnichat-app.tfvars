service_name      = "omnichat-app"
image_repository  = "omnichat-app"
cpu               = 256 # 1 small task
memory            = 512
desired_count     = 1
autoscaling       = null
alarm_routing     = "none"
path_patterns     = ["/*"]
listener_priority = 100
uses_database     = true

# Scales to zero at night (and stays off at weekends)
schedule = {
  scale_down_cron = "cron(0 21 * * ? *)"
  scale_up_cron   = "cron(0 8 ? * MON-FRI *)"
  timezone        = "Asia/Hong_Kong"
}
