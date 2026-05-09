# -*- mode: ruby -*-
# vi: set ft=ruby :
#
# Arquitectura:
#   Cliente → VIP 192.168.56.100 (Keepalived)
#     ├── LB1 192.168.56.10 (HAProxy master)
#     └── LB2 192.168.56.11 (HAProxy backup)
#           ↓                    ↓
#   VM-A 192.168.56.20        VM-B 192.168.56.21
#   ├── web-server (Flask)     └── web-server (Flask)
#   └── bd-container (MySQL)       (conecta a MySQL en VM-A)

Vagrant.configure("2") do |config|

  config.vm.box = "ubuntu/jammy64"

  # ── LB1: HAProxy master + Keepalived ─────────────────────────────────────
  config.vm.define "lb1" do |lb1|
    lb1.vm.hostname = "lb1"
    lb1.vm.network "private_network", ip: "192.168.56.10"
    lb1.vm.network "forwarded_port", guest: 80,   host: 8080   # dashboard
    lb1.vm.network "forwarded_port", guest: 8404, host: 8404   # HAProxy stats
    lb1.vm.provider "virtualbox" do |vb|
      vb.name   = "sensor-lb1"
      vb.memory = "512"
      vb.cpus   = 1
    end
    lb1.vm.provision "shell", path: "scripts/provision_lb.sh",
      args: ["master", "192.168.56.10", "192.168.56.11"]
  end

  # ── LB2: HAProxy backup + Keepalived ─────────────────────────────────────
  config.vm.define "lb2" do |lb2|
    lb2.vm.hostname = "lb2"
    lb2.vm.network "private_network", ip: "192.168.56.11"
    lb2.vm.network "forwarded_port", guest: 80, host: 8081     # fallback directo
    lb2.vm.provider "virtualbox" do |vb|
      vb.name   = "sensor-lb2"
      vb.memory = "512"
      vb.cpus   = 1
    end
    lb2.vm.provision "shell", path: "scripts/provision_lb.sh",
      args: ["backup", "192.168.56.11", "192.168.56.10"]
  end

  # ── VM-A: LXD → web-server (Flask) + bd-container (MySQL) ────────────────
  config.vm.define "vm-a" do |vma|
    vma.vm.hostname = "vm-a"
    vma.vm.network "private_network", ip: "192.168.56.20"
    vma.vm.synced_folder "./app", "/home/vagrant/app", create: true
    vma.vm.provider "virtualbox" do |vb|
      vb.name   = "sensor-vm-a"
      vb.memory = "2048"
      vb.cpus   = 2
    end
    vma.vm.provision "shell", path: "scripts/provision_vma.sh"
  end

  # ── VM-B: LXD → web-server (Flask, conecta a MySQL en VM-A) ──────────────
  config.vm.define "vm-b" do |vmb|
    vmb.vm.hostname = "vm-b"
    vmb.vm.network "private_network", ip: "192.168.56.21"
    vmb.vm.synced_folder "./app", "/home/vagrant/app", create: true
    vmb.vm.provider "virtualbox" do |vb|
      vb.name   = "sensor-vm-b"
      vb.memory = "1024"
      vb.cpus   = 1
    end
    vmb.vm.provision "shell", path: "scripts/provision_vmb.sh"
  end

end
