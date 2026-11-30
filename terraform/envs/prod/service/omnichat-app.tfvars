service_name      = "omnichat-app"
image_repository  = "omnichat-app"
cpu               = 512
memory            = 1024
desired_count     = 4
autoscaling       = { min = 4, max = 20, cpu_target = 60 } # 4-20 tasks, autoscaling
schedule          = null
alarm_routing     = "page" # paging alarms
path_patterns     = ["/*"]
listener_priority = 100
uses_database     = true
