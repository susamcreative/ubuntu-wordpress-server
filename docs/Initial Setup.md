**Guides**: **1. Initial Setup** → [2. Install LEMP](Install%20LEMP.md) → [3. WordPress](Wordpress.md) → [4. Automation](Automation.md) → [5. Security Monitoring](Security%20Monitoring.md) → [6. Maintenance](Maintenance.md)

# Initial Setup

## Choose Your Names

Words between underscores stand for something of yours. Download this repository to your computer, open the guides and `.zshrc` in a text editor, and replace these everywhere:

- `_user_` → the username you want on the server
- `_server_alias_` → a short name for the server, for example `web1`
- `_ip_of_the_server_` → its IP address, which you get in the next step

You can then copy every command as it is.

## Create the Server

Any provider works: Hetzner, DigitalOcean, Vultr, AWS and so on.

- **System**: Ubuntu 26.04 LTS
- **Memory**: 2 GB or more (1 GB works for one small site)
- **Disk**: 20 GB or more. Backups need several times the size of your sites
- **SSH key**: upload your public key while you create the server
- **Provider's firewall**, if there is one: open ports 22, 80 and 443

Log in. Some providers use `root` instead of `ubuntu`
```
ssh ubuntu@_ip_of_the_server_
```

The first time, your computer asks whether you trust the server. Type `yes`.

## Create Your User

Create a user of your own. It has no password: you log in with your SSH key
```
sudo adduser --disabled-password --gecos "" _user_
```

Let it use `sudo` without a password
```
echo '_user_ ALL=(ALL:ALL) NOPASSWD: ALL' | sudo tee /etc/sudoers.d/_user_
sudo chmod 440 /etc/sudoers.d/_user_
```

Give it the SSH key you just logged in with
```
sudo install -d -m 700 -o _user_ -g _user_ /home/_user_/.ssh
sudo install -m 600 -o _user_ -g _user_ ~/.ssh/authorized_keys /home/_user_/.ssh/authorized_keys
```

On your computer, add the server to `~/.ssh/config`
```
Host _server_alias_
Hostname _ip_of_the_server_
User _user_
```

Log in with the new user. All further commands run as this user
```
ssh _server_alias_
```

Remove the user that the provider created, if there is one
```
sudo userdel -r ubuntu
```

## Lock Down SSH

Bots try passwords on every server, all day. Turn off passwords and the root login, so that only your key works. The file name starts with `00` because SSH uses the first value it finds, and some providers ship a file that turns passwords back on
```
printf 'PermitRootLogin no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' | sudo tee /etc/ssh/sshd_config.d/00-hardening.conf
sudo sshd -t && sudo systemctl restart ssh
```

**Before you close this window**, log in from a second one. Then check on your computer that a password is refused. It should say `Permission denied (publickey)`
```
ssh -o PubkeyAuthentication=no _server_alias_
```

## Set the Hostname and Time Zone

The hostname appears in alerts, and logs and scheduled tasks use the time zone. `UTC` avoids surprises when clocks change
```
sudo hostnamectl hostname _server_alias_
sudo timedatectl set-timezone UTC
```

## Update the System

```
sudo apt update && sudo apt full-upgrade
sudo apt autoremove
sudo reboot
```

From now on, Ubuntu installs its security updates every day by itself. Check that both lines end in `"1"`
```
cat /etc/apt/apt.conf.d/20auto-upgrades
```

Some updates need a restart. Let the server do that at a quiet hour
```
printf 'Unattended-Upgrade::Automatic-Reboot "true";\nUnattended-Upgrade::Automatic-Reboot-Time "04:30";\n' | sudo tee /etc/apt/apt.conf.d/52reboot
```

## Set Up the Firewall

Allow SSH and the websites, and nothing else
```
sudo ufw allow OpenSSH
sudo ufw allow http
sudo ufw allow https
sudo ufw enable
sudo ufw status
```

Fail2ban blocks addresses that keep trying to log in
```
sudo apt install fail2ban
sudo fail2ban-client status sshd
```

## Add Swap Space

Swap keeps the server alive when the memory is full. Check whether there is some already
```
sudo swapon --show
```

If that shows nothing, create 1 GB
```
sudo fallocate -l 1G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
```

Use it only when it is really needed
```
printf 'vm.swappiness=10\nvm.vfs_cache_pressure=50\n' | sudo tee /etc/sysctl.d/60-swap.conf
sudo systemctl restart systemd-sysctl
```

## Create the Folders

| Folder | What it is for |
| --- | --- |
| `~/www` | The websites, one folder each |
| `~/apps` | The scripts of this repository |
| `~/backups` | Backups |
| `~/logs` | Logs |
| `~/cache` | nginx's page cache |
| `~/purge` | Where a website asks for its cache to be cleared |

```
mkdir -p ~/www ~/apps/sites.d ~/backups ~/logs ~/cache ~/purge
```

Every website runs as a user of its own (see [Site Users](Site%20Users.md)). nginx and those users pass through your home folder to reach the websites, but they must not look around in it. `711` means exactly that
```
chmod 711 ~ ~/www ~/cache ~/purge
```

Close the rest. Backups hold passwords and personal data, `apps` holds scripts that run as root, and logs show your visitors' addresses
```
chmod 700 ~/backups
chmod 750 ~/apps ~/logs
sudo chgrp www-data ~/logs
```

Upload the scripts from your computer, in the folder of this repository
```
scp -r apps/* _server_alias_:apps/
```

## Optional

**Another SSH port.** It keeps the logs quiet, but does not make the server safer. Open the port in your provider's firewall first, or you lock yourself out. This sets port 2222 for SSH, the firewall and Fail2ban
```
echo 'Port 2222' | sudo tee /etc/ssh/sshd_config.d/10-port.conf
printf '[sshd]\nport = 2222\n' | sudo tee /etc/fail2ban/jail.d/port.local
sudo ufw allow 2222
sudo systemctl daemon-reload
sudo systemctl restart ssh.socket fail2ban
```
Add `Port 2222` to `~/.ssh/config` on your computer, log in from a second window, and only then close the old port with `sudo ufw delete allow OpenSSH`.

**System information at login, and a process viewer**
```
sudo apt install landscape-common htop
```

**A nicer shell**: zsh with oh-my-zsh, the Powerlevel10k theme and command highlighting
```
sudo apt install zsh bc
sudo chsh -s "$(which zsh)" _user_
sh -c "$(wget https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh -O -)"
git clone --depth=1 https://github.com/romkatv/powerlevel10k.git ~/.oh-my-zsh/custom/themes/powerlevel10k
git clone https://github.com/zsh-users/zsh-syntax-highlighting.git ~/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting
```
Then upload the configuration from your computer, and log in again
```
scp .zshrc _server_alias_:
```

**NEXT STEP** → [Install LEMP](Install%20LEMP.md)
