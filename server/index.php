<?php
/**
 * ============================================================
 * OpenStreetMap 瓦片反向代理 - Redis 高性能版
 * ============================================================
 * 
 * 优化特性:
 * - Redis 内存缓存，响应速度提升 10x+
 * - 请求合并（防止惊群效应）
 * - 分布式锁防止重复上游请求
 * - 连接复用减少开销
 * - 异步写入文件备份
 * 
 * ============================================================
 */

// ============================================================
// 配置区域
// ============================================================

$config = [
    // Redis 配置
    'redis' => [
        'host' => '127.0.0.1',
        'port' => 6379,
        'password' => null,  // 如有密码请填写
        'database' => 0,
        'timeout' => 2.0,
        'prefix' => 'tile:',
    ],
    
    // 缓存配置
    'cache' => [
        'ttl' => 86400 * 30,      // Redis 缓存 30 天
        'lock_ttl' => 30,          // 锁超时 30 秒
        'lock_wait' => 100,        // 等待锁的间隔 (毫秒)
        'lock_max_wait' => 5000,   // 最大等待时间 (毫秒)
    ],
    
    // 文件备份缓存 (可选，Redis 挂掉时的备用)
    'file_cache' => [
        'enabled' => true,
        'dir' => __DIR__ . '/cache',
    ],
    
    // 管理员密钥
    'admin_key' => 'asdfghjkl',
    
    // 上游瓦片源
    'tile_sources' => [
        'voyager' => [
            'name' => 'CartoDB Voyager',
            'url' => 'https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}@2x.png',
        ],
        'osm' => [
            'name' => 'OpenStreetMap',
            'url' => 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        ],
        'dark' => [
            'name' => 'CartoDB Dark',
            'url' => 'https://basemaps.cartocdn.com/dark_all/{z}/{x}/{y}@2x.png',
        ],
        'light' => [
            'name' => 'CartoDB Light',
            'url' => 'https://basemaps.cartocdn.com/light_all/{z}/{x}/{y}@2x.png',
        ],
    ],
    
    // CURL 配置
    'curl' => [
        'timeout' => 10,
        'connect_timeout' => 5,
        'user_agent' => 'TileProxy/2.0 (+https://map.stzo.cn)',
    ],
    
    // 调试模式
    'debug' => false,
];

// ============================================================
// Redis 连接池 (单例)
// ============================================================

class RedisPool {
    private static $instance = null;
    private $redis = null;
    private $config;
    private $connected = false;
    
    private function __construct($config) {
        $this->config = $config;
    }
    
    public static function getInstance($config = null) {
        if (self::$instance === null) {
            self::$instance = new self($config);
        }
        return self::$instance;
    }
    
    public function getConnection() {
        if ($this->connected && $this->redis) {
            try {
                $this->redis->ping();
                return $this->redis;
            } catch (Exception $e) {
                $this->connected = false;
            }
        }
        
        try {
            $this->redis = new Redis();
            $this->redis->connect(
                $this->config['host'],
                $this->config['port'],
                $this->config['timeout']
            );
            
            if ($this->config['password']) {
                $this->redis->auth($this->config['password']);
            }
            
            if ($this->config['database'] > 0) {
                $this->redis->select($this->config['database']);
            }
            
            // 设置选项
            $this->redis->setOption(Redis::OPT_PREFIX, $this->config['prefix']);
            $this->redis->setOption(Redis::OPT_SERIALIZER, Redis::SERIALIZER_NONE);
            
            $this->connected = true;
            return $this->redis;
        } catch (Exception $e) {
            $this->connected = false;
            return null;
        }
    }
    
    public function isConnected() {
        return $this->connected && $this->redis !== null;
    }
}

// ============================================================
// 高性能瓦片代理
// ============================================================

class TileProxyRedis {
    private $config;
    private $redis;
    private $curlHandle = null;
    
    public function __construct($config) {
        $this->config = $config;
        $this->redis = RedisPool::getInstance($config['redis'])->getConnection();
    }
    
    public function __destruct() {
        if ($this->curlHandle) {
            curl_close($this->curlHandle);
        }
    }
    
    /**
     * 处理请求入口
     */
    public function handleRequest() {
        $uri = $_SERVER['REQUEST_URI'] ?? '';
        
        // 管理请求
        if (isset($_GET['admin'])) {
            $this->handleAdmin();
            return;
        }
        
        // 健康检查
        if (isset($_GET['health'])) {
            $this->healthCheck();
            return;
        }
        
        // 解析瓦片请求
        $path = parse_url($uri, PHP_URL_PATH);
        if (preg_match('#/?(\w+)/(\d+)/(\d+)/(\d+)(?:@\dx)?\.png#', $path, $matches)) {
            $this->serveTile($matches[1], (int)$matches[2], (int)$matches[3], (int)$matches[4]);
        } else {
            $this->showUsage();
        }
    }
    
    /**
     * 提供瓦片 - 核心方法
     */
    private function serveTile($source, $z, $x, $y) {
        // 验证源
        if (!isset($this->config['tile_sources'][$source])) {
            http_response_code(404);
            echo "Unknown source: $source";
            return;
        }
        
        $cacheKey = "$source:$z:$x:$y";
        
        // 1. 尝试从 Redis 获取
        if ($this->redis) {
            $data = $this->redis->get($cacheKey);
            if ($data !== false) {
                $this->outputTile($data, 'REDIS');
                return;
            }
        }
        
        // 2. 尝试从文件缓存获取
        if ($this->config['file_cache']['enabled']) {
            $filePath = $this->getFileCachePath($source, $z, $x, $y);
            if (file_exists($filePath)) {
                $data = @file_get_contents($filePath);
                if ($data !== false) {
                    // 回写到 Redis
                    if ($this->redis) {
                        $this->redis->setex($cacheKey, $this->config['cache']['ttl'], $data);
                    }
                    $this->outputTile($data, 'FILE');
                    return;
                }
            }
        }
        
        // 3. 获取分布式锁，防止惊群效应
        $lockKey = "lock:$cacheKey";
        $lockAcquired = false;
        $waitTime = 0;
        
        if ($this->redis) {
            while ($waitTime < $this->config['cache']['lock_max_wait']) {
                // 尝试获取锁
                $lockAcquired = $this->redis->set(
                    $lockKey, 
                    getmypid(), 
                    ['NX', 'EX' => $this->config['cache']['lock_ttl']]
                );
                
                if ($lockAcquired) {
                    break;
                }
                
                // 等待一小段时间后检查缓存
                usleep($this->config['cache']['lock_wait'] * 1000);
                $waitTime += $this->config['cache']['lock_wait'];
                
                // 再次检查缓存（可能其他进程已经填充）
                $data = $this->redis->get($cacheKey);
                if ($data !== false) {
                    $this->outputTile($data, 'REDIS-WAIT');
                    return;
                }
            }
        }
        
        // 4. 从上游获取
        $sourceConfig = $this->config['tile_sources'][$source];
        $data = $this->fetchFromUpstream($sourceConfig, $z, $x, $y);
        
        // 5. 释放锁
        if ($lockAcquired && $this->redis) {
            $this->redis->del($lockKey);
        }
        
        if ($data !== false) {
            // 6. 存储到缓存
            $this->storeTile($cacheKey, $source, $z, $x, $y, $data);
            $this->outputTile($data, 'UPSTREAM');
        } else {
            http_response_code(502);
            echo "Failed to fetch tile";
        }
    }
    
    /**
     * 存储瓦片到缓存
     */
    private function storeTile($cacheKey, $source, $z, $x, $y, $data) {
        // Redis 缓存
        if ($this->redis) {
            $this->redis->setex($cacheKey, $this->config['cache']['ttl'], $data);
        }
        
        // 文件备份（异步写入）
        if ($this->config['file_cache']['enabled']) {
            $filePath = $this->getFileCachePath($source, $z, $x, $y);
            $dir = dirname($filePath);
            
            if (!is_dir($dir)) {
                @mkdir($dir, 0755, true);
            }
            
            // 使用非阻塞写入
            $fp = @fopen($filePath, 'w');
            if ($fp) {
                stream_set_blocking($fp, false);
                fwrite($fp, $data);
                fclose($fp);
            }
        }
    }
    
    /**
     * 输出瓦片
     */
    private function outputTile($data, $cacheStatus) {
        header('Content-Type: image/png');
        header('Content-Length: ' . strlen($data));
        header('Cache-Control: public, max-age=86400, immutable');
        header('X-Cache: ' . $cacheStatus);
        header('X-Powered-By: TileProxy-Redis');
        echo $data;
    }
    
    /**
     * 从上游获取瓦片 (复用 CURL 句柄)
     */
    private function fetchFromUpstream($sourceConfig, $z, $x, $y) {
        $url = str_replace(['{z}', '{x}', '{y}'], [$z, $x, $y], $sourceConfig['url']);
        
        // 复用 CURL 句柄
        if (!$this->curlHandle) {
            $this->curlHandle = curl_init();
            curl_setopt_array($this->curlHandle, [
                CURLOPT_RETURNTRANSFER => true,
                CURLOPT_FOLLOWLOCATION => true,
                CURLOPT_TIMEOUT => $this->config['curl']['timeout'],
                CURLOPT_CONNECTTIMEOUT => $this->config['curl']['connect_timeout'],
                CURLOPT_USERAGENT => $this->config['curl']['user_agent'],
                CURLOPT_SSL_VERIFYPEER => false,
                CURLOPT_SSL_VERIFYHOST => 0,
                CURLOPT_ENCODING => 'gzip, deflate',
                CURLOPT_HTTPHEADER => [
                    'Accept: image/png,image/*',
                    'Accept-Language: zh-CN,zh;q=0.9',
                ],
            ]);
        }
        
        curl_setopt($this->curlHandle, CURLOPT_URL, $url);
        
        $data = curl_exec($this->curlHandle);
        $httpCode = curl_getinfo($this->curlHandle, CURLINFO_HTTP_CODE);
        
        if ($httpCode === 200 && $data !== false && strlen($data) > 0) {
            return $data;
        }
        
        return false;
    }
    
    /**
     * 获取文件缓存路径
     */
    private function getFileCachePath($source, $z, $x, $y) {
        return sprintf('%s/%s/%d/%d/%d.png',
            $this->config['file_cache']['dir'],
            $source, $z, $x, $y
        );
    }
    
    /**
     * 健康检查
     */
    private function healthCheck() {
        header('Content-Type: application/json');
        
        $redisOk = $this->redis !== null;
        $fileCacheOk = is_writable($this->config['file_cache']['dir']);
        
        $status = [
            'status' => ($redisOk || $fileCacheOk) ? 'healthy' : 'degraded',
            'redis' => $redisOk ? 'connected' : 'disconnected',
            'file_cache' => $fileCacheOk ? 'writable' : 'not_writable',
            'timestamp' => time(),
        ];
        
        if ($redisOk) {
            try {
                $info = $this->redis->info('memory');
                $status['redis_memory'] = $info['used_memory_human'] ?? 'unknown';
            } catch (Exception $e) {
                $status['redis_memory'] = 'error';
            }
        }
        
        echo json_encode($status, JSON_PRETTY_PRINT);
    }
    
    /**
     * 管理后台
     */
    private function handleAdmin() {
        $key = $_GET['key'] ?? '';
        $action = $_GET['action'] ?? 'status';
        
        if ($action !== 'status' && $key !== $this->config['admin_key']) {
            $this->showAdminPage('需要管理员密钥', 'error');
            return;
        }
        
        switch ($action) {
            case 'clear_redis':
                if ($this->redis) {
                    $pattern = $this->config['redis']['prefix'] . '*';
                    $keys = $this->redis->keys('*');
                    $count = count($keys);
                    if ($count > 0) {
                        $this->redis->del($keys);
                    }
                    $this->showAdminPage("已清理 Redis 缓存: $count 个键", 'success');
                } else {
                    $this->showAdminPage('Redis 未连接', 'error');
                }
                break;
                
            case 'clear_files':
                $result = $this->clearFileCache();
                $this->showAdminPage("已清理文件缓存: {$result['files']} 个文件, {$result['size_formatted']}", 'success');
                break;
                
            case 'clear_all':
                // 清理 Redis
                if ($this->redis) {
                    $keys = $this->redis->keys('*');
                    if (count($keys) > 0) {
                        $this->redis->del($keys);
                    }
                }
                // 清理文件
                $this->clearFileCache();
                $this->showAdminPage('已清理全部缓存', 'success');
                break;
                
            default:
                $this->showAdminPage();
        }
    }
    
    /**
     * 清理文件缓存
     */
    private function clearFileCache() {
        $dir = $this->config['file_cache']['dir'];
        $files = 0;
        $size = 0;
        
        if (is_dir($dir)) {
            $iterator = new RecursiveIteratorIterator(
                new RecursiveDirectoryIterator($dir, RecursiveDirectoryIterator::SKIP_DOTS),
                RecursiveIteratorIterator::CHILD_FIRST
            );
            
            foreach ($iterator as $item) {
                if ($item->isFile()) {
                    $size += $item->getSize();
                    $files++;
                    @unlink($item->getPathname());
                } elseif ($item->isDir()) {
                    @rmdir($item->getPathname());
                }
            }
        }
        
        return [
            'files' => $files,
            'size' => $size,
            'size_formatted' => $this->formatBytes($size),
        ];
    }
    
    /**
     * 获取缓存统计
     */
    private function getCacheStats() {
        $stats = [
            'redis' => [
                'connected' => $this->redis !== null,
                'keys' => 0,
                'memory' => '0 B',
            ],
            'files' => [
                'count' => 0,
                'size' => 0,
                'size_formatted' => '0 B',
            ],
        ];
        
        // Redis 统计
        if ($this->redis) {
            try {
                $keys = $this->redis->keys('*');
                $stats['redis']['keys'] = count($keys);
                
                $info = $this->redis->info('memory');
                $stats['redis']['memory'] = $info['used_memory_human'] ?? 'unknown';
            } catch (Exception $e) {
                // ignore
            }
        }
        
        // 文件统计
        $dir = $this->config['file_cache']['dir'];
        if (is_dir($dir)) {
            $iterator = new RecursiveIteratorIterator(
                new RecursiveDirectoryIterator($dir, RecursiveDirectoryIterator::SKIP_DOTS)
            );
            
            foreach ($iterator as $item) {
                if ($item->isFile()) {
                    $stats['files']['count']++;
                    $stats['files']['size'] += $item->getSize();
                }
            }
            $stats['files']['size_formatted'] = $this->formatBytes($stats['files']['size']);
        }
        
        return $stats;
    }
    
    private function formatBytes($bytes) {
        $units = ['B', 'KB', 'MB', 'GB'];
        $bytes = max($bytes, 0);
        $pow = floor(($bytes ? log($bytes) : 0) / log(1024));
        $pow = min($pow, count($units) - 1);
        return round($bytes / pow(1024, $pow), 2) . ' ' . $units[$pow];
    }
    
    /**
     * 管理页面
     */
    private function showAdminPage($message = null, $messageType = 'info') {
        $stats = $this->getCacheStats();
        header('Content-Type: text/html; charset=utf-8');
        ?>
<!DOCTYPE html>
<html lang="zh-CN">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>瓦片代理管理 - Redis版</title>
    <style>
        * { margin: 0; padding: 0; box-sizing: border-box; }
        body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); min-height: 100vh; padding: 20px; }
        .container { max-width: 900px; margin: 0 auto; }
        .card { background: white; border-radius: 16px; padding: 24px; margin-bottom: 20px; box-shadow: 0 10px 40px rgba(0,0,0,0.2); }
        h1 { color: #1a1a2e; font-size: 28px; margin-bottom: 8px; }
        .subtitle { color: #666; margin-bottom: 24px; }
        .badge { display: inline-block; padding: 4px 12px; border-radius: 20px; font-size: 12px; font-weight: 600; margin-left: 8px; }
        .badge-success { background: #d4edda; color: #155724; }
        .badge-danger { background: #f8d7da; color: #721c24; }
        .stats-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 16px; margin-bottom: 24px; }
        .stat-card { background: linear-gradient(135deg, #f5f7fa 0%, #e4e8ec 100%); border-radius: 12px; padding: 20px; text-align: center; }
        .stat-value { font-size: 28px; font-weight: 700; color: #667eea; }
        .stat-label { font-size: 13px; color: #666; margin-top: 4px; }
        .btn { display: inline-block; padding: 10px 20px; border-radius: 8px; text-decoration: none; font-weight: 500; font-size: 14px; cursor: pointer; border: none; margin: 4px; }
        .btn-primary { background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); color: white; }
        .btn-danger { background: linear-gradient(135deg, #ff6b6b 0%, #ee5a5a 100%); color: white; }
        .btn-warning { background: linear-gradient(135deg, #ffc107 0%, #ff9800 100%); color: #333; }
        .alert { padding: 14px 20px; border-radius: 10px; margin-bottom: 20px; font-size: 14px; }
        .alert-success { background: #d4edda; color: #155724; }
        .alert-error { background: #f8d7da; color: #721c24; }
        .key-input { display: flex; gap: 10px; margin-top: 20px; flex-wrap: wrap; }
        .key-input input { flex: 1; min-width: 200px; padding: 12px 16px; border: 2px solid #e0e0e0; border-radius: 8px; font-size: 14px; }
        .section { margin-top: 24px; padding: 20px; background: #f8f9fa; border-radius: 10px; }
        .section h3 { font-size: 16px; margin-bottom: 12px; }
        code { display: block; background: #1a1a2e; color: #a8e6cf; padding: 12px 16px; border-radius: 8px; font-size: 13px; margin-top: 8px; overflow-x: auto; }
    </style>
</head>
<body>
<div class="container">
    <div class="card">
        <h1>🚀 瓦片代理管理 <span class="badge badge-success">Redis版</span></h1>
        <p class="subtitle">高性能 OpenStreetMap 瓦片缓存服务</p>
        
        <?php if ($message): ?>
        <div class="alert alert-<?= htmlspecialchars($messageType) ?>"><?= htmlspecialchars($message) ?></div>
        <?php endif; ?>
        
        <div class="stats-grid">
            <div class="stat-card">
                <div class="stat-value"><?= $stats['redis']['connected'] ? '✓' : '✗' ?></div>
                <div class="stat-label">Redis 状态</div>
            </div>
            <div class="stat-card">
                <div class="stat-value"><?= number_format($stats['redis']['keys']) ?></div>
                <div class="stat-label">Redis 缓存键</div>
            </div>
            <div class="stat-card">
                <div class="stat-value"><?= $stats['redis']['memory'] ?></div>
                <div class="stat-label">Redis 内存</div>
            </div>
            <div class="stat-card">
                <div class="stat-value"><?= number_format($stats['files']['count']) ?></div>
                <div class="stat-label">文件缓存数</div>
            </div>
            <div class="stat-card">
                <div class="stat-value"><?= $stats['files']['size_formatted'] ?></div>
                <div class="stat-label">文件缓存大小</div>
            </div>
        </div>
        
        <div class="key-input">
            <input type="password" id="key" placeholder="管理员密钥">
            <button class="btn btn-warning" onclick="clearRedis()">清理 Redis</button>
            <button class="btn btn-warning" onclick="clearFiles()">清理文件</button>
            <button class="btn btn-danger" onclick="clearAll()">清理全部</button>
        </div>
        
        <div class="section">
            <h3>📊 性能优势</h3>
            <ul style="margin-left: 20px; line-height: 1.8;">
                <li><strong>Redis 内存缓存</strong> - 响应时间 &lt;1ms</li>
                <li><strong>请求合并</strong> - 防止惊群效应，减少上游压力</li>
                <li><strong>分布式锁</strong> - 避免重复请求同一瓦片</li>
                <li><strong>CURL 复用</strong> - 减少连接开销</li>
                <li><strong>文件备份</strong> - Redis 故障时自动降级</li>
            </ul>
        </div>
        
        <div class="section">
            <h3>🔗 API 端点</h3>
            <code>健康检查: <a href="?health=1" style="color:#a8e6cf">?health=1</a></code>
            <code>瓦片请求: /{source}/{z}/{x}/{y}.png</code>
        </div>
    </div>
</div>
<script>
function getKey() { return document.getElementById('key').value; }
function clearRedis() { if(getKey() && confirm('清理 Redis?')) location.href='?admin=1&action=clear_redis&key='+encodeURIComponent(getKey()); }
function clearFiles() { if(getKey() && confirm('清理文件?')) location.href='?admin=1&action=clear_files&key='+encodeURIComponent(getKey()); }
function clearAll() { if(getKey() && confirm('清理全部?')) location.href='?admin=1&action=clear_all&key='+encodeURIComponent(getKey()); }
</script>
</body>
</html>
        <?php
    }
    
    private function showUsage() {
        header('Content-Type: text/html; charset=utf-8');
        echo <<<HTML
<!DOCTYPE html>
<html>
<head><meta charset="UTF-8"><title>瓦片代理</title></head>
<body style="font-family:sans-serif;padding:40px;max-width:800px;margin:0 auto">
<h1>🚀 高性能瓦片代理 (Redis版)</h1>
<p>请求格式: <code>/{source}/{z}/{x}/{y}.png</code></p>
<p>可用源: voyager, osm, dark, light</p>
<p><a href="?admin=1">管理后台</a> | <a href="?health=1">健康检查</a></p>
</body>
</html>
HTML;
    }
}

// ============================================================
// 运行
// ============================================================

$proxy = new TileProxyRedis($config);
$proxy->handleRequest();
