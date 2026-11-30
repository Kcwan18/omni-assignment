# Internal services reuse the same generic service stack.
service_name      = "internal-admin"
image_repository  = "internal-admin"
cpu               = 256
memory            = 512
desired_count     = 1
alarm_routing     = "ticket"
path_patterns     = ["/admin/*"]
listener_priority = 100
