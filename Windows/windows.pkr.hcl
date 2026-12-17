packer {
  required_plugins {
    amazon = {
      version = ">= 1.3.0"
      source  = "github.com/hashicorp/amazon"
    }
    windows-update = {
      version = ">= 0.16.0"
      source  = "github.com/rgl/windows-update"
    }
  }
}

variable "access_key" { type = string }
variable "secret_key" { type = string }

variable "winrm_password" {
  type      = string
  sensitive = true
}

locals {
  timestamp = formatdate("YYYYMMDD-hhmm", timestamp())
}

source "amazon-ebs" "jenkins_windows" {
  access_key             = var.access_key
  secret_key             = var.secret_key
  region                 = "eu-north-1"
  skip_region_validation = true

  instance_type = "m7i-flex.large"

  source_ami_filter {
    filters = {
      name                = "Windows_Server-2025-English-Full-Base-*"
      root-device-type    = "ebs"
      virtualization-type = "hvm"
    }
    owners      = ["amazon"]
    most_recent = true
  }

  user_data = templatefile("${path.root}/files/bootstrap_win.pkrtpl", { password = var.winrm_password })

  communicator   = "winrm"
  winrm_username = "Administrator"
  winrm_password = var.winrm_password
  winrm_port     = 5986
  winrm_use_ssl  = true
  winrm_insecure = true
  winrm_timeout  = "30m"

  temporary_security_group_source_public_ip = true
  disable_stop_instance                     = true

  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = 30
    volume_type           = "gp3"
    delete_on_termination = true
  }

  ami_name = "win2025-jenkins-${local.timestamp}"
}

build {
  sources = ["source.amazon-ebs.jenkins_windows"]

  provisioner "powershell" {
    inline = ["Set-TimeZone -Id 'FLE Standard Time'"]
  }

  provisioner "windows-update" {
    search_criteria = "IsInstalled=0"
    filters         = ["exclude:$_.Title -like '*Preview*'", "include:$true"]
    update_limit    = 25
  }
  provisioner "windows-restart" {
    restart_timeout = "30m"
  }

  provisioner "powershell" {
    script = "${path.root}/files/01_install_java_jenkins.ps1"
  }
  provisioner "powershell" {
    script = "${path.root}/files/02_verify_build.ps1"
  }

  provisioner "file" {
    source      = "${path.root}/files/03_jenkins_firstboot.ps1"
    destination = "C:/ProgramData/Jenkins-init/jenkins-firstboot.ps1"
  }
  provisioner "powershell" {
    inline = [
      "$action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\\ProgramData\\Jenkins-init\\jenkins-firstboot.ps1'",
      "$trigger   = New-ScheduledTaskTrigger -AtStartup",
      "$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest",
      "Register-ScheduledTask -TaskName 'Jenkins-FirstBoot' -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null",
      "Get-ScheduledTask -TaskName 'Jenkins-FirstBoot' | Format-Table TaskName, State -AutoSize"
    ]
  }

  provisioner "powershell" {
    inline = [
      "Remove-Item -Path 'C:/jenkins-build' -Recurse -Force -ErrorAction SilentlyContinue",
      "Remove-Item -Path 'C:/ProgramData/Jenkins_creds' -Recurse -Force -ErrorAction SilentlyContinue",
      "& 'C:/Program Files/Amazon/EC2Launch/ec2launch.exe' reset --block",
      "& 'C:/Program Files/Amazon/EC2Launch/ec2launch.exe' sysprep --shutdown --block"
    ]
  }
}
