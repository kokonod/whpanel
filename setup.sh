#!/bin/bash

# ============================================
# VPS Control Panel Complete Setup Script
# Version: 1.0
# Usage: curl -sSL https://your-backup-vps.com/vps-panel.sh | bash
# ============================================

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Configuration
MASTER_PORT="2554"
CLIENT_BASE_PORT="8000"
VPS_IP=$(curl -s ifconfig.me)
ADMIN_EMAIL="admin@$(hostname).com"

# Create log file
LOG_FILE="/tmp/panel-setup.log"
exec > >(tee -a "$LOG_FILE")
exec 2>&1

echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}     VPS Control Panel Installation - Complete Solution${NC}"
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo ""

# Function to generate random password
gen_pass() {
    openssl rand -base64 12 | tr -d "=+/" | cut -c1-16
}

# Generate credentials
MASTER_PASSWORD=$(gen_pass)
ADMIN_USER="admin"
MYSQL_ROOT_PASS=$(gen_pass)
FTP_PASS=$(gen_pass)

echo -e "${YELLOW}[1/8] Setting up system...${NC}"
# Set hostname
hostnamectl set-hostname vps-panel
echo "127.0.0.1 localhost vps-panel" >> /etc/hosts

echo -e "${YELLOW}[2/8] Installing packages...${NC}"
apt update -qq
apt install -y -qq apache2 php8.1 php8.1-cli php8.1-mysql php8.1-curl \
  php8.1-zip php8.1-xml php8.1-mbstring libapache2-mod-php8.1 \
  mariadb-server mariadb-client pure-ftpd certbot python3-certbot-apache \
  curl wget unzip ufw

echo -e "${YELLOW}[3/8] Installing WP-CLI...${NC}"
curl -s -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
chmod +x wp-cli.phar && mv wp-cli.phar /usr/local/bin/wp

echo -e "${YELLOW}[4/8] Configuring services...${NC}"
# Configure MySQL
mysql -e "ALTER USER 'root'@'localhost' IDENTIFIED BY '$MYSQL_ROOT_PASS';" 2>/dev/null
mysql -e "DELETE FROM mysql.user WHERE User='';" 2>/dev/null
mysql -e "DELETE FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');" 2>/dev/null
mysql -e "DROP DATABASE IF EXISTS test;" 2>/dev/null
mysql -e "FLUSH PRIVILEGES;" 2>/dev/null

# Configure FTP
echo "yes" > /etc/pure-ftpd/conf/ChrootEveryone
echo "yes" > /etc/pure-ftpd/conf/NoAnonymous
systemctl restart pure-ftpd

# Configure Apache ports
cat > /etc/apache2/ports.conf << EOF
Listen 80
Listen $MASTER_PORT
Listen 443
EOF

# Enable modules
a2enmod rewrite ssl headers proxy proxy_http 2>/dev/null

echo -e "${YELLOW}[5/8] Creating directory structure...${NC}"
mkdir -p /var/www/{control-panel,client-portals,domains}
mkdir -p /etc/control-panel

echo -e "${YELLOW}[6/8] Creating Master Control Panel...${NC}"
# Master panel PHP file
cat > /var/www/control-panel/index.php << 'EOF'
<?php
session_start();
$config_file = '/etc/control-panel/config.json';
$admin_user = 'ADMIN_USER_PLACEHOLDER';
$admin_pass_hash = 'ADMIN_PASS_HASH_PLACEHOLDER';

// Login check
if ($_POST['login']) {
    if ($_POST['username'] === $admin_user && password_verify($_POST['password'], $admin_pass_hash)) {
        $_SESSION['admin'] = true;
    }
}
if (!isset($_SESSION['admin']) || !$_SESSION['admin']) {
    echo '<!DOCTYPE html>
    <html><head><title>Admin Login</title>
    <style>body{font-family:Arial;display:flex;justify-content:center;align-items:center;height:100vh;background:linear-gradient(135deg,#667eea 0%,#764ba2 100%);}
    .login{background:white;padding:40px;border-radius:10px;box-shadow:0 0 20px rgba(0,0,0,0.1);}
    input{margin:10px 0;padding:10px;width:100%;} button{background:#667eea;color:white;padding:10px;border:none;border-radius:5px;cursor:pointer;width:100%;}
    </style></head>
    <body><div class="login"><h2>Master Control Panel</h2>
    <form method="POST"><input type="text" name="username" placeholder="Username" required>
    <input type="password" name="password" placeholder="Password" required>
    <button type="submit" name="login">Login</button></form></div></body></html>';
    exit;
}

$config = file_exists($config_file) ? json_decode(file_get_contents($config_file), true) : [];

// Add domain
if ($_POST['add_domain']) {
    $domain = trim($_POST['domain']);
    $client_port = (int)$_POST['client_port'];
    $ftp_pass = $_POST['ftp_pass'];
    
    $ftp_user = 'ftp_' . str_replace('.', '_', $domain);
    shell_exec("useradd -m -d /var/www/domains/$domain/public_html -s /bin/false $ftp_user 2>/dev/null");
    shell_exec("echo '$ftp_user:$ftp_pass' | chpasswd");
    
    mkdir("/var/www/domains/$domain/public_html", 0755, true);
    chown($ftp_user, "/var/www/domains/$domain/public_html");
    
    $vhost = "<VirtualHost *:80>\n    ServerName $domain\n    DocumentRoot /var/www/domains/$domain/public_html\n</VirtualHost>";
    file_put_contents("/etc/apache2/sites-available/$domain.conf", $vhost);
    shell_exec("a2ensite $domain.conf");
    
    // Create client portal
    $portal_dir = "/var/www/client-portals/port_$client_port";
    mkdir($portal_dir, 0755, true);
    $portal_php = '<?php
    $domain = "' . $domain . '";
    $site_path = "/var/www/domains/' . $domain . '/public_html";
    
    if ($_FILES["file"]) {
        move_uploaded_file($_FILES["file"]["tmp_name"], $site_path . "/" . $_FILES["file"]["name"]);
        $msg = "✅ File uploaded!";
    }
    if ($_POST["install_wp"]) {
        shell_exec("cd $site_path && wp core download --allow-root");
        shell_exec("cd $site_path && wp config create --dbname={$_POST["db_name"]} --dbuser={$_POST["db_user"]} --dbpass={$_POST["db_pass"]} --allow-root");
        shell_exec("cd $site_path && wp core install --url=\"http://$domain\" --title=\"{$_POST["site_title"]}\" --admin_user=\"{$_POST["admin_user"]}\" --admin_password=\"{$_POST["admin_pass"]}\" --admin_email=\"{$_POST["admin_email"]}\" --allow-root");
        $msg = "✅ WordPress installed!";
    }
    if ($_POST["install_ssl"]) {
        shell_exec("certbot --apache -d $domain --non-interactive --agree-tos --email admin@$domain");
        $msg = "✅ SSL installed!";
    }
    if ($_POST["create_db"]) {
        shell_exec("mysql -e \"CREATE DATABASE {$_POST["db_name"]};\"");
        shell_exec("mysql -e \"CREATE USER {$_POST["db_user"]}@localhost IDENTIFIED BY {$_POST["db_pass"]};\"");
        shell_exec("mysql -e \"GRANT ALL ON {$_POST["db_name"]}.* TO {$_POST["db_user"]}@localhost;\"");
        $msg = "✅ Database created!";
    }
    ?>
    <!DOCTYPE html>
    <html>
    <head><title>Client Portal - <?php echo $domain; ?></title>
    <style>
        body{font-family:Arial;background:#f0f0f0;margin:0;}
        .header{background:#27ae60;color:white;padding:20px;}
        .container{max-width:900px;margin:20px auto;background:white;padding:20px;border-radius:8px;box-shadow:0 2px 4px rgba(0,0,0,0.1);}
        .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:20px;}
        .card{border:1px solid #ddd;padding:15px;border-radius:8px;}
        h2{font-size:18px;margin-bottom:10px;}
        input,select{width:100%;padding:8px;margin:5px 0;border:1px solid #ddd;border-radius:4px;}
        button{background:#27ae60;color:white;padding:10px;border:none;border-radius:4px;cursor:pointer;width:100%;}
        .msg{background:#d4edda;color:#155724;padding:10px;border-radius:4px;margin-bottom:15px;}
    </style>
    </head>
    <body>
    <div class="header"><h1>🌐 Client Portal: <?php echo $domain; ?></h1></div>
    <div class="container">
        <?php if($msg) echo "<div class=\"msg\">$msg</div>"; ?>
        <div class="grid">
            <div class="card">
                <h2>📁 File Manager</h2>
                <form method="POST" enctype="multipart/form-data"><input type="file" name="file"><button type="submit">Upload</button></form>
                <hr><h3>Current Files:</h3><?php foreach(scandir($site_path) as $f) if(!in_array($f, [".",".."])) echo "📄 $f<br>"; ?>
            </div>
            <div class="card">
                <h2>📝 WordPress Installer</h2>
                <form method="POST"><input type="text" name="site_title" placeholder="Site Title" required><input type="text" name="admin_user" placeholder="Admin User" required><input type="password" name="admin_pass" placeholder="Admin Password" required><input type="email" name="admin_email" placeholder="Admin Email" required><input type="text" name="db_name" placeholder="Database Name" required><input type="text" name="db_user" placeholder="DB User" required><input type="password" name="db_pass" placeholder="DB Password" required><button type="submit" name="install_wp">Install WordPress</button></form>
            </div>
            <div class="card">
                <h2>🔒 SSL Certificate</h2>
                <form method="POST"><button type="submit" name="install_ssl">Install Let\'s Encrypt SSL</button></form>
            </div>
            <div class="card">
                <h2>🗄️ Database Creator</h2>
                <form method="POST"><input type="text" name="db_name" placeholder="Database Name" required><input type="text" name="db_user" placeholder="DB User" required><input type="password" name="db_pass" placeholder="DB Password" required><button type="submit" name="create_db">Create Database</button></form>
            </div>
            <div class="card">
                <h2>📡 FTP Access</h2>
                <p><strong>Server:</strong> ' . $_SERVER["SERVER_ADDR"] . '<br><strong>Username:</strong> ' . $ftp_user . '<br><strong>Password:</strong> (provided by admin)<br><strong>Port:</strong> 21</p>
            </div>
        </div>
    </div>
    </body>
    </html>';
    
    file_put_contents("$portal_dir/index.php", $portal_php);
    shell_exec("cd $portal_dir && nohup php -S 0.0.0.0:$client_port > /dev/null 2>&1 &");
    
    $config[$domain] = ['created'=>date('Y-m-d'), 'ftp_user'=>$ftp_user, 'client_port'=>$client_port, 'ftp_pass'=>$ftp_pass];
    file_put_contents($config_file, json_encode($config));
    shell_exec("systemctl reload apache2");
    echo "<div style='background:#d4edda;padding:15px;margin:20px 0;border-radius:5px'><strong>✅ Domain $domain created!</strong><br>🌐 Point A record: $domain → {$_SERVER['SERVER_ADDR']}<br>🔑 Client Portal: http://{$_SERVER['SERVER_ADDR']}:$client_port</div>";
}

// Delete domain
if ($_POST['delete_domain']) {
    $domain = $_POST['domain'];
    shell_exec("a2dissite $domain.conf");
    unset($config[$domain]);
    file_put_contents($config_file, json_encode($config));
    shell_exec("systemctl reload apache2");
    echo "<div style='background:#f8d7da;padding:15px;margin:20px 0;border-radius:5px'><strong>✅ Domain removed</strong></div>";
}
?>
<!DOCTYPE html>
<html>
<head><title>Master Control Panel</title>
<style>
    *{margin:0;padding:0;box-sizing:border-box;}
    body{font-family:system-ui;background:#f5f5f5;}
    .header{background:#2c3e50;color:white;padding:20px;}
    .container{max-width:1000px;margin:20px auto;padding:20px;}
    .card{background:white;border-radius:8px;padding:20px;margin-bottom:20px;box-shadow:0 2px 4px rgba(0,0,0,0.1);}
    input,button{padding:10px;margin:5px 0;border-radius:4px;}
    input{width:100%;border:1px solid #ddd;}
    button{background:#3498db;color:white;border:none;cursor:pointer;}
    .delete-btn{background:#e74c3c;}
    table{width:100%;border-collapse:collapse;}
    th,td{padding:10px;text-align:left;border-bottom:1px solid #ddd;}
</style>
</head>
<body>
<div class="header"><h1>🔧 Master Control Panel</h1><p>VPS: <?php echo $_SERVER['SERVER_ADDR']; ?> | Port: <?php echo $MASTER_PORT_PLACEHOLDER; ?></p></div>
<div class="container">
    <div class="card">
        <h2>➕ Add New Domain</h2>
        <form method="POST">
            <input type="text" name="domain" placeholder="example.com" required>
            <input type="number" name="client_port" placeholder="Client Portal Port (e.g., 8001-9000)" required>
            <input type="text" name="ftp_pass" placeholder="FTP Password" required>
            <button type="submit" name="add_domain">Create Domain + Client Portal</button>
        </form>
    </div>
    <div class="card">
        <h2>📋 Manage Domains</h2>
        <table><th>Domain</th><th>FTP User</th><th>Client Portal</th><th>Action</th></tr>
        <?php foreach($config as $domain=>$info): ?>
        <tr><td><?=$domain?></td><td><?=$info['ftp_user']?></td><td><a href="http://<?=$_SERVER['SERVER_ADDR']?>:<?=$info['client_port']?>" target="_blank">Port <?=$info['client_port']?> →</a></td>
        <td><form method="POST" onsubmit="return confirm('Delete?')"><input type="hidden" name="domain" value="<?=$domain?>"><button type="submit" name="delete_domain" class="delete-btn">Delete</button></form></td></tr>
        <?php endforeach; ?>
        </table>
    </div>
</div>
</body>
</html>
EOF

# Replace placeholders in master panel
MASTER_PORT_PLACEHOLDER="$MASTER_PORT"
ADMIN_PASS_HASH=$(php -r "echo password_hash('$MASTER_PASSWORD', PASSWORD_DEFAULT);")
sed -i "s/ADMIN_USER_PLACEHOLDER/$ADMIN_USER/g" /var/www/control-panel/index.php
sed -i "s|ADMIN_PASS_HASH_PLACEHOLDER|$ADMIN_PASS_HASH|g" /var/www/control-panel/index.php
sed -i "s/MASTER_PORT_PLACEHOLDER/$MASTER_PORT_PLACEHOLDER/g" /var/www/control-panel/index.php

echo -e "${YELLOW}[7/8] Configuring Apache...${NC}"
# Master panel virtual host
cat > /etc/apache2/sites-available/control-panel.conf << EOF
<VirtualHost *:$MASTER_PORT>
    DocumentRoot /var/www/control-panel
    <Directory /var/www/control-panel>
        Options Indexes FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>
</VirtualHost>
EOF

# Default site
cat > /etc/apache2/sites-available/000-default.conf << EOF
<VirtualHost *:80>
    DocumentRoot /var/www/html
    <Directory /var/www/html>
        Options Indexes FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>
</VirtualHost>
EOF

echo "<h1>Welcome to your VPS</h1><p>Server IP: $VPS_IP</p>" > /var/www/html/index.html

a2ensite control-panel.conf 2>/dev/null
a2dissite 000-default.conf 2>/dev/null
a2ensite 000-default.conf 2>/dev/null

# Test and restart
apache2ctl configtest
systemctl restart apache2

echo -e "${YELLOW}[8/8] Configuring firewall...${NC}"
ufw --force disable 2>/dev/null
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw allow 21/tcp
ufw allow $MASTER_PORT/tcp
ufw allow $CLIENT_BASE_PORT:$((CLIENT_BASE_PORT+200))/tcp
echo "y" | ufw enable 2>/dev/null

# Create startup script for client portals
cat > /etc/systemd/system/client-portals.service << EOF
[Unit]
Description=Client Portals Service
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/start-portals.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

cat > /usr/local/bin/start-portals.sh << EOF
#!/bin/bash
sleep 5
for port in \$(ls /var/www/client-portals/ | grep -oP 'port_\K\d+'); do
    cd /var/www/client-portals/port_\$port
    pgrep -f "php -S 0.0.0.0:\$port" || nohup php -S 0.0.0.0:\$port > /dev/null 2>&1 &
done
EOF
chmod +x /usr/local/bin/start-portals.sh
systemctl daemon-reload
systemctl enable client-portals.service

# Save credentials
cat > /root/panel-credentials.txt << EOF
═══════════════════════════════════════════════════════════════
  ✅ VPS CONTROL PANEL INSTALLATION COMPLETE!
═══════════════════════════════════════════════════════════════

📍 MASTER PANEL (ADMIN):
   URL: http://$VPS_IP:$MASTER_PORT
   Username: $ADMIN_USER
   Password: $MASTER_PASSWORD

📍 MYSQL DATABASE:
   Root Password: $MYSQL_ROOT_PASS

📍 FTP (Master Account - for system):
   Server: $VPS_IP
   Port: 21
   Username: root
   Password: $FTP_PASS

═══════════════════════════════════════════════════════════════
  HOW TO USE:
═══════════════════════════════════════════════════════════════

1. Login to Master Panel using above credentials
2. Click "Add New Domain"
3. Enter domain name, choose a port (e.g., 8001), set FTP password
4. Tell your client to go to http://$VPS_IP:8001
5. Client can now:
   - Upload files
   - Install WordPress (1-click)
   - Install SSL
   - Create databases
   - Get FTP access

📍 DNS SETUP (IMPORTANT):
   Point your domain's A record to: $VPS_IP

📍 AUTOMATIC BACKUP:
   This script can be re-run at any time to reset

═══════════════════════════════════════════════════════════════
EOF

# Clear screen and show credentials
clear
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo -e "${GREEN}              INSTALLATION COMPLETE! 🎉${NC}"
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
echo ""
cat /root/panel-credentials.txt
echo ""
echo -e "${YELLOW}📁 Credentials saved to: /root/panel-credentials.txt${NC}"
echo -e "${YELLOW}📝 Log file: $LOG_FILE${NC}"
echo ""
echo -e "${GREEN}════════════════════════════════════════════════════════════${NC}"
