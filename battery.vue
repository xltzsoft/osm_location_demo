<template>
  <view class="app-container" :class="darkMode ? 'theme-dark' : 'theme-light'" :style="[themeStyle, { paddingTop: safeAreaTop + 'px' }]">
    
    <view class="bg-ambiance"></view>

    <view class="custom-nav" :style="{ top: safeAreaTop + 'px', paddingRight: headerPaddingRight + 'px' }">
      <view class="nav-left" @click="goBack">
        <view class="icon-btn small">
            <text class="back-icon">←</text>
        </view>
        <text class="page-title">电池详情</text>
      </view>
      <view class="nav-right" @click="switchDevice">
        <view class="switch-btn">
            <text class="action-icon">⇄</text>
            <text class="action-text">切换</text>
        </view>
      </view>
    </view>
    <view style="height: 60px;"></view>

    <scroll-view scroll-y class="scroll-content" :show-scrollbar="false">
      
      <view class="status-card-compact" :class="{ 'connected': isConnected }">
        <view class="status-indicator">
          <view class="dot" :class="{ 'animate-pulse': (isScanning || isConnecting) && !isConnected }"></view>
          <text class="status-label">{{ statusText }}</text>
        </view>
        <text class="device-name" v-if="deviceName">{{ deviceName }}</text>
      </view>

      <view class="md-card elevated highlight-card">
        <view class="soc-section">
            <view class="soc-circle">
                <text class="soc-value" :class="socClass">{{ batteryData.soc }}<text class="soc-unit">%</text></text>
                <text class="soc-label">剩余电量</text>
            </view>
            
            <view class="main-params">
                <view class="param-item">
                    <text class="param-label">总电压 (V)</text>
                    <text class="param-value color-primary">{{ batteryData.voltage }}</text>
                </view>
                <view class="param-item">
                    <text class="param-label">实时电流 (A)</text>
                    <text class="param-value color-primary">{{ batteryData.current }}</text>
                </view>
                <view class="param-item">
                    <text class="param-label">功率 (W)</text>
                    <text class="param-value">{{ calculatePower }}</text>
                </view>
            </view>
        </view>
        
        <view class="divider"></view>
        
        <view class="info-grid">
            <view class="info-item">
                <text class="info-label">BMS状态</text>
                <view class="status-tag" :class="batteryData.statusStr === '异常' ? 'tag-red' : 'tag-blue'">
                    <text>{{ batteryData.statusStr }}</text>
                </view>
            </view>
            <view class="info-item">
                <text class="info-label">环境温度</text>
                <text class="temp-text">{{ batteryData.temp }}°C</text>
            </view>
        </view>
      </view>

      <view class="section-header">单体电压 (20串)</view>
      <view class="md-card elevated cells-card">
        <view class="cells-grid">
            <view class="cell-item" v-for="(item, index) in displayCells" :key="index">
                <view class="cell-header">
                    <text class="cell-index">#{{ index + 1 }}</text>
                    <text class="cell-val">{{ item.val }} <text class="cell-unit">mV</text></text>
                </view>
                <view class="cell-progress-track">
                    <view class="cell-progress-fill" :style="{ width: item.width, background: item.color }"></view>
                </view>
            </view>
        </view>
      </view>

      <view style="height: 40px;"></view>
    </scroll-view>

    <view class="modal-mask" v-if="showDeviceModal">
      <view class="modal-content">
        <text class="modal-title">选择电池设备</text>
        <scroll-view scroll-y class="device-list">
            <view v-if="deviceList.length === 0" class="empty-tip">
                <view class="loading-spinner"></view>
                <text>正在扫描蓝牙设备...</text>
                <text style="font-size:12px;color:#999;margin-top:4px;">请确保手机蓝牙和定位已开启</text>
            </view>
            <view 
                class="device-item" 
                v-for="(item, index) in deviceList" 
                :key="item.deviceId"
                @click="selectDevice(item)"
            >
                <view class="device-info">
                    <text class="device-name-text">{{ item.name || '未知设备' }}</text>
                    <text class="device-id-text">信号: {{ item.RSSI }} dBm</text>
                </view>
                <view class="device-action">连接</view>
            </view>
        </scroll-view>
        <view class="modal-footer">
            <view class="cancel-btn" @click="goBack">取消</view>
        </view>
      </view>
    </view>

  </view>
</template>

<script>
const SERVICE_UUID_PREFIX = '00008900';
const AUTH_CHAR_UUID_PREFIX = '00008901';
const DATA_CHAR_UUID_PREFIX = '00008902'; 
const CELL_1_10_UUID_PREFIX = '00008903';
const CELL_11_20_UUID_PREFIX = '00008904';
const WARN_CHAR_UUID_PREFIX = '00008905';

const AUTH_PAYLOAD = new Uint8Array(17).fill(0xFF).buffer;

export default {
  data() {
    return {
      safeAreaTop: 40,
      headerPaddingRight: 16,
      
      darkMode: false,
      currentColorIndex: 0,
      primaryColors: [
        { label: '海王星蓝', hex: '#0061A4' },
        { label: '极光紫', hex: '#6750A4' },
        { label: '火焰橙', hex: '#BF360C' },
        { label: '森系绿', hex: '#006D3E' },
        { label: '殷红', hex: '#B3261E' }
      ],

      isScanning: false,
      isConnecting: false, // 新增：连接中状态锁
      isConnected: false,
      statusText: '初始化...',
      
      deviceName: '',
      deviceId: '',
      targetDeviceId: '',
      showDeviceModal: false,
      deviceList: [],
      
      serviceId: '',
      charIds: { auth: '', data: '', cellA: '', cellB: '', warn: '' },
      batteryData: {
          soc: 0, voltage: '0.00', current: '0.00', temp: 0, statusStr: '---',
          cells: new Array(20).fill(0)
      },
      pollTimer: null,
      authSuccess: false,
      reconnectTimer: null // 新增：重连定时器句柄
    }
  },
  computed: {
    calculatePower() {
        const v = parseFloat(this.batteryData.voltage);
        const i = parseFloat(this.batteryData.current);
        if (isNaN(v) || isNaN(i)) return '0.0';
        return (v * Math.abs(i)).toFixed(1);
    },
    themeStyle() {
      const isDark = this.darkMode;
      const colorObj = this.primaryColors[this.currentColorIndex] || this.primaryColors[0];
      const hex = colorObj.hex;
      const rgb = this.hexToRgb(hex);
      const bgOpacity = isDark ? 0.15 : 0.12; 
      return {
        '--md-primary': hex,
        '--md-primary-rgb': rgb,
        '--md-primary-container': `rgba(${rgb}, 0.2)`,
        '--bg-gradient-color': `rgba(${rgb}, ${bgOpacity})`
      }
    },
    socClass() {
        const soc = this.batteryData.soc;
        if(soc > 50) return 'text-success';
        if(soc > 20) return 'text-warning';
        return 'text-danger';
    },
    displayCells() {
        return this.batteryData.cells.map(mv => {
            let pct = (mv - 2500) / (4200 - 2500) * 100;
            pct = Math.max(0, Math.min(100, pct));
            let color = 'var(--md-primary)';
            if (mv < 3000 || mv > 4250) color = '#CF6679'; 
            return { val: mv, width: pct + '%', color: color };
        });
    }
  },
  onLoad() {
    const sysInfo = uni.getSystemInfoSync();
    this.safeAreaTop = sysInfo.statusBarHeight || 20;
    
    // 计算胶囊位置
    // #ifdef MP-WEIXIN
    const menuButtonInfo = uni.getMenuButtonBoundingClientRect();
    this.headerPaddingRight = (sysInfo.windowWidth - menuButtonInfo.left) + 10;
    // #endif
    
    const savedDevice = uni.getStorageSync('boundBatteryDevice');
    if (savedDevice && savedDevice.deviceId) {
        this.targetDeviceId = savedDevice.deviceId;
        this.deviceName = savedDevice.name;
        this.statusText = '准备连接...';
        this.showDeviceModal = false;
    } else {
        this.statusText = '请选择设备';
        this.showDeviceModal = true;
    }

    this.checkPermissions();
  },
  onShow() {
    const storedDark = uni.getStorageSync('darkMode');
    if (storedDark !== '') this.darkMode = storedDark;
    const storedColorIdx = uni.getStorageSync('colorIndex');
    if (storedColorIdx !== '') this.currentColorIndex = storedColorIdx;
  },
  onUnload() {
    this.cleanUpConnection();
    uni.closeBluetoothAdapter();
  },
  methods: {
    goBack() {
        uni.navigateBack();
    },
    hexToRgb(hex) {
      if (!hex) return '0, 97, 164';
      const result = /^#?([a-f\d]{2})([a-f\d]{2})([a-f\d]{2})$/i.exec(hex);
      return result ? `${parseInt(result[1], 16)}, ${parseInt(result[2], 16)}, ${parseInt(result[3], 16)}` : '0, 97, 164';
    },
    
    // 清理连接资源
    cleanUpConnection() {
        this.stopPolling();
        if(this.reconnectTimer) clearTimeout(this.reconnectTimer);
        if (this.deviceId) {
            uni.closeBLEConnection({ deviceId: this.deviceId });
        }
        this.isConnected = false;
        this.isConnecting = false;
        this.authSuccess = false;
        this.isScanning = false;
        this.deviceId = ''; // 清空ID，防止残留
        uni.stopBluetoothDevicesDiscovery();
    },

    switchDevice() {
        uni.showModal({
            title: '切换设备',
            content: '确定要断开当前连接并重新选择设备吗？',
            success: (res) => {
                if (res.confirm) {
                    uni.removeStorageSync('boundBatteryDevice');
                    this.targetDeviceId = '';
                    this.cleanUpConnection();
                    
                    this.deviceName = '';
                    this.deviceList = [];
                    this.showDeviceModal = true;
                    this.startScan();
                }
            }
        });
    },

    selectDevice(device) {
        this.showDeviceModal = false;
        this.deviceName = device.name || device.localName;
        this.targetDeviceId = device.deviceId;
        uni.setStorageSync('boundBatteryDevice', {
            deviceId: device.deviceId,
            name: this.deviceName
        });
        this.connectDevice(device.deviceId);
    },

    // --- 权限检查 ---
    async checkPermissions() {
        // #ifdef MP-WEIXIN
        try {
            // 获取用户授权设置
            const res = await uni.getSetting();
            if (!res.authSetting['scope.userLocation']) {
                // 如果未授权，发起授权请求
                await uni.authorize({ scope: 'scope.userLocation' });
            }
            // 授权成功后初始化蓝牙
            this.initBluetooth();
        } catch (e) {
            this.statusText = '需要定位权限才能扫描蓝牙';
            uni.showModal({
                title: '权限提示',
                content: '扫描蓝牙设备需要定位权限，请在设置中开启',
                showCancel: false,
                success: () => {
                    uni.openSetting({
                        success: (res) => {
                            if (res.authSetting['scope.userLocation']) {
                                this.initBluetooth();
                            }
                        }
                    });
                }
            });
        }
        // #endif
        
        // #ifndef MP-WEIXIN
        this.initBluetooth();
        // #endif
    },

    // --- Bluetooth 核心 ---
    async initBluetooth() {
        try {
            await uni.openBluetoothAdapter();
            
            // 监听连接状态
            uni.onBLEConnectionStateChange(res => {
                // 注意：这里我们只处理“意外断开”的情况
                if (!res.connected && res.deviceId === this.deviceId) {
                    console.log('监测到断开连接');
                    this.isConnected = false;
                    this.authSuccess = false;
                    this.stopPolling();
                    this.statusText = '连接断开，1秒后重连...';
                    
                    // 关键修复：不要立即重连，等待蓝牙栈释放
                    if(this.reconnectTimer) clearTimeout(this.reconnectTimer);
                    this.reconnectTimer = setTimeout(() => {
                        this.handleReconnect();
                    }, 1500); 
                }
            });
            
            this.startScan();
        } catch (e) {
            this.statusText = '请开启手机蓝牙';
            console.error(e);
        }
    },
    
    // 断线重连处理
    handleReconnect() {
        if (!this.targetDeviceId) return;
        
        // 确保先关闭旧连接
        this.cleanUpConnection(); 
        // 恢复 targetDeviceId，因为 cleanUp 会清除 deviceId
        // (deviceId 是当前连接的，targetDeviceId 是保存的)
        
        console.log('开始重连流程...');
        this.startScan();
    },
    
    async startScan() {
        if (this.isScanning) return;
        
        // 每次扫描前确保之前的连接尝试已停止
        uni.stopBluetoothDevicesDiscovery();
        
        this.isScanning = true;
        if (!this.targetDeviceId) this.statusText = '扫描附近设备...';
        else this.statusText = '搜索设备...';
        
        uni.onBluetoothDeviceFound((res) => {
            const dev = res.devices[0];
            const name = dev.name || dev.localName || '';
            if (!name) return;

            // 模式 A: 自动重连
            if (this.targetDeviceId) {
                if (dev.deviceId === this.targetDeviceId) {
                    this.deviceName = name;
                    this.connectDevice(dev.deviceId);
                }
                return;
            }

            // 模式 B: 列表选择
            const idx = this.deviceList.findIndex(d => d.deviceId === dev.deviceId);
            if (idx === -1) {
                this.deviceList.push(dev);
            } else {
                this.$set(this.deviceList, idx, dev);
            }
        });

        uni.startBluetoothDevicesDiscovery({ allowDuplicatesKey: true });
    },
    
    async connectDevice(deviceId) {
        // 防止重复连接
        if (this.isConnecting || (this.isConnected && this.deviceId === deviceId)) return;
        
        // 立即停止扫描，节省资源
        uni.stopBluetoothDevicesDiscovery();
        this.isScanning = false;
        this.isConnecting = true;
        this.statusText = '正在连接...';
        
        // 关键修复：连接前先尝试关闭，确保干净的连接环境
        try { await uni.closeBLEConnection({ deviceId }); } catch(e) {}

        try {
            await uni.createBLEConnection({ deviceId });
            this.deviceId = deviceId; // 记录当前连接ID
            this.statusText = '发现服务...';
            
            // 延时等待服务准备就绪
            setTimeout(async () => {
                try {
                    const res = await uni.getBLEDeviceServices({ deviceId });
                    const targetService = res.services.find(s => s.uuid.toUpperCase().includes(SERVICE_UUID_PREFIX));
                    if (targetService) {
                        this.serviceId = targetService.uuid;
                        await this.getCharacteristics();
                    } else {
                        throw new Error('未找到电池服务');
                    }
                } catch(err) {
                    console.error(err);
                    this.statusText = '服务发现失败，重试...';
                    this.isConnecting = false;
                    this.handleReconnect();
                }
            }, 1500); // 增加延时到 1.5s 提高成功率
            
        } catch (e) {
            console.error('连接失败', e);
            this.statusText = '连接失败，重试中...';
            this.isConnecting = false;
            // 连接失败后，稍作等待再重试扫描
            setTimeout(() => this.startScan(), 1000);
        }
    },
    
    async getCharacteristics() {
        this.statusText = '获取特征值...';
        try {
            const res = await uni.getBLEDeviceCharacteristics({
                deviceId: this.deviceId,
                serviceId: this.serviceId
            });
            
            res.characteristics.forEach(c => {
                const uuid = c.uuid.toUpperCase();
                if (uuid.includes(AUTH_CHAR_UUID_PREFIX)) this.charIds.auth = c.uuid;
                if (uuid.includes(DATA_CHAR_UUID_PREFIX)) this.charIds.data = c.uuid;
                if (uuid.includes(CELL_1_10_UUID_PREFIX)) this.charIds.cellA = c.uuid;
                if (uuid.includes(CELL_11_20_UUID_PREFIX)) this.charIds.cellB = c.uuid;
                if (uuid.includes(WARN_CHAR_UUID_PREFIX)) this.charIds.warn = c.uuid;
            });

            uni.onBLECharacteristicValueChange((res) => {
                this.handleNotifyData(res.characteristicId, res.value);
            });

            this.startAuth();
        } catch (e) {
            this.statusText = '特征值错误';
            this.isConnecting = false;
            this.handleReconnect();
        }
    },
    
    async startAuth() {
        this.statusText = '正在鉴权...';
        if (!this.charIds.auth) return;

        try {
            await uni.notifyBLECharacteristicValueChange({
                deviceId: this.deviceId,
                serviceId: this.serviceId,
                characteristicId: this.charIds.auth,
                state: true
            });

            setTimeout(async () => {
                 await uni.writeBLECharacteristicValue({
                    deviceId: this.deviceId,
                    serviceId: this.serviceId,
                    characteristicId: this.charIds.auth,
                    value: AUTH_PAYLOAD
                });
            }, 300);
        } catch(e) {
            this.statusText = '鉴权通道异常';
            this.isConnecting = false;
        }
    },
    
    async onAuthSuccess() {
        if (this.authSuccess) return;
        this.authSuccess = true;
        this.isConnected = true;
        this.isConnecting = false; // 连接流程结束
        this.statusText = '已连接';
        this.startPolling();
    },

    startPolling() {
        if(this.pollTimer) clearInterval(this.pollTimer);
        this.readAllData();
        this.pollTimer = setInterval(() => { this.readAllData(); }, 1000); 
    },
    
    async readAllData() {
        if(!this.authSuccess || !this.deviceId) return;
        const targets = [this.charIds.data, this.charIds.cellA, this.charIds.cellB, this.charIds.warn];
        for (let charId of targets) {
            if(charId) {
                try {
                    await uni.readBLECharacteristicValue({
                        deviceId: this.deviceId,
                        serviceId: this.serviceId,
                        characteristicId: charId
                    });
                } catch (e) {
                    // 读取失败通常意味着连接已不稳定
                    console.log('读取失败', e);
                }
                await new Promise(r => setTimeout(r, 150)); 
            }
        }
    },
    
    stopPolling() {
        if(this.pollTimer) clearInterval(this.pollTimer);
    },

    handleNotifyData(uuid, buffer) {
        const charUUID = uuid.toUpperCase();
        const dataView = new DataView(buffer);

        if (charUUID.includes(AUTH_CHAR_UUID_PREFIX)) {
            if (dataView.getUint8(0) === 0x00) this.onAuthSuccess();
            return;
        }

        if (charUUID.includes(DATA_CHAR_UUID_PREFIX)) {
            const voltage = dataView.getUint16(1, false);
            this.batteryData.voltage = (voltage / 100).toFixed(2);

            const current = dataView.getInt16(3, false);
            this.batteryData.current = (current / 100).toFixed(2);

            this.batteryData.soc = dataView.getUint8(5);
            
            const statusMap = { 0: '放电中', 1: '充电中', 2: '负载连接', 3: '充电器连接', 4: '空载' };
            const statusByte = dataView.getUint8(8);
            this.batteryData.statusStr = statusMap[statusByte] || '未知';

            this.batteryData.temp = dataView.getInt8(12);
            return;
        }

        if (charUUID.includes(CELL_1_10_UUID_PREFIX)) {
            for (let i = 0; i < 10; i++) {
                if (buffer.byteLength >= (i + 1) * 2) {
                     this.$set(this.batteryData.cells, i, dataView.getUint16(i * 2, false));
                }
            }
            return;
        }

        if (charUUID.includes(CELL_11_20_UUID_PREFIX)) {
             for (let i = 0; i < 10; i++) {
                if (buffer.byteLength >= (i + 1) * 2) {
                     this.$set(this.batteryData.cells, 10 + i, dataView.getUint16(i * 2, false));
                }
            }
            return;
        }
    }
  }
}
</script>

<style scoped>
/* ... 样式保持不变 ... */
/* 为了节省篇幅，样式代码与上一版本完全一致，请确保不要删除原有的 style 标签内容 */
.theme-light {
  --sys-surface: #F8FAFC;
  --sys-surface-container: #F1F5F9;
  --sys-surface-container-low: #FFFFFF;
  --sys-on-surface: #191C1E;
  --sys-on-surface-variant: #44474E;
  --sys-outline-variant: #CAC4D0;
  --sys-primary: #0061A4; 
  --shadow-2: 0 4px 12px -2px rgba(0, 0, 0, 0.08);
}
.theme-dark {
  --sys-surface: #111318;
  --sys-surface-container: #2A2D35;
  --sys-surface-container-low: #1F2229;
  --sys-on-surface: #E2E2E6;
  --sys-on-surface-variant: #C4C7C5;
  --sys-outline-variant: #44474E;
  --sys-primary: #9ECAFF; 
  --shadow-2: 0 4px 12px rgba(0,0,0,0.4);
}

.app-container {
  min-height: 100vh;
  background: var(--sys-surface);
  color: var(--sys-on-surface);
  position: relative;
  overflow: hidden;
}

.bg-ambiance {
  position: absolute; top: -20vh; left: 0; right: 0; height: 80vh;
  background: radial-gradient(circle at 50% 0%, var(--bg-gradient-color), transparent 70%);
  pointer-events: none; z-index: 0;
}

/* 导航栏 */
.custom-nav {
  position: absolute; left: 0; right: 0; height: 44px;
  display: flex; align-items: center; justify-content: space-between; padding: 0 16px;
  z-index: 10;
}
.nav-left { display: flex; align-items: center; gap: 8px; }
.nav-right { padding: 4px 0; } /* 修正：移除多余的水平padding */

.switch-btn {
    display: flex; align-items: center; gap: 4px;
    background: rgba(255,255,255,0.2); /* 增加一点背景让点击区域更明显 */
    padding: 6px 12px; border-radius: 100px;
    backdrop-filter: blur(4px);
}
.action-icon { font-size: 16px; color: var(--sys-primary); }
.action-text { font-size: 13px; color: var(--sys-primary); font-weight: 600; }

.icon-btn.small {
    width: 32px; height: 32px; border-radius: 16px;
    background: var(--sys-surface-container);
    display: flex; align-items: center; justify-content: center;
}
.back-icon { font-size: 18px; font-weight: bold; color: var(--sys-on-surface); }
.page-title { font-size: 18px; font-weight: 700; color: var(--sys-on-surface); }

/* 状态条 */
.status-card-compact {
  display: flex; justify-content: space-between; align-items: center;
  background: var(--sys-surface-container); padding: 8px 16px;
  border-radius: 50px; margin-bottom: 24px;
}
.status-indicator { display: flex; align-items: center; gap: 8px; }
.dot { width: 8px; height: 8px; background: #999; border-radius: 50%; }
.connected .dot { background: #4ADE80; box-shadow: 0 0 8px #4ADE80; }
.animate-pulse { animation: pulse 1.5s infinite; }
.status-label { font-size: 13px; color: var(--sys-on-surface-variant); font-weight: 500; }
.device-name { font-size: 12px; font-weight: bold; opacity: 0.6; }

/* 核心卡片 */
.md-card {
  border-radius: 24px; padding: 24px; margin-bottom: 16px;
  background: var(--sys-surface-container-low);
  box-shadow: var(--shadow-2);
}
.highlight-card {
  position: relative;
  border: 1px solid var(--sys-outline-variant);
  background: rgba(255,255,255,0.02);
  backdrop-filter: blur(10px);
}

.soc-section { display: flex; justify-content: space-between; align-items: center; margin-bottom: 20px; }
.soc-circle { display: flex; flex-direction: column; align-items: baseline; }
.soc-value { font-size: 48px; font-weight: 800; line-height: 1; letter-spacing: -1px; }
.soc-unit { font-size: 16px; font-weight: 600; margin-left: 2px; }
.soc-label { font-size: 13px; color: var(--sys-on-surface-variant); margin-top: 4px; }

.main-params { display: flex; flex-direction: column; gap: 8px; align-items: flex-end; }
.param-item { display: flex; align-items: baseline; gap: 8px; }
.param-label { font-size: 12px; color: var(--sys-on-surface-variant); }
.param-value { font-size: 20px; font-weight: 700; font-family: monospace; }
.color-primary { color: var(--md-primary); }

.text-success { color: #4ADE80; }
.text-warning { color: #FFB74D; }
.text-danger { color: #CF6679; }

.divider { height: 1px; background: var(--sys-outline-variant); opacity: 0.3; margin-bottom: 16px; }

.info-grid { display: flex; justify-content: space-between; }
.info-item { display: flex; flex-direction: column; gap: 4px; }
.info-label { font-size: 12px; color: var(--sys-on-surface-variant); }
.status-tag { padding: 2px 8px; border-radius: 6px; font-size: 12px; font-weight: 600; display: inline-block; }
.tag-blue { background: var(--md-primary-container); color: var(--md-primary); }
.tag-red { background: #FFEBEE; color: #CF6679; }
.temp-text { font-size: 16px; font-weight: 600; color: var(--sys-on-surface); }

/* 单体电压列表 */
.section-header { font-size: 14px; font-weight: 600; color: var(--md-primary); margin: 8px 0 8px 8px; }
.cells-card { padding: 16px; }
.cells-grid { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
.cell-item {
    background: var(--sys-surface-container);
    padding: 10px; border-radius: 12px;
    display: flex; flex-direction: column; gap: 6px;
}
.cell-header { display: flex; justify-content: space-between; align-items: center; }
.cell-index { font-size: 11px; color: var(--sys-on-surface-variant); font-weight: 600; }
.cell-val { font-size: 14px; font-weight: 700; font-family: monospace; color: var(--sys-on-surface); }
.cell-unit { font-size: 10px; font-weight: normal; color: var(--sys-on-surface-variant); }
.cell-progress-track { height: 4px; background: rgba(0,0,0,0.05); border-radius: 2px; overflow: hidden; }
.cell-progress-fill { height: 100%; border-radius: 2px; transition: width 0.3s ease; }

/* 弹窗样式 */
.modal-mask {
    position: fixed; top: 0; left: 0; right: 0; bottom: 0;
    background: rgba(0,0,0,0.6); z-index: 999;
    display: flex; align-items: center; justify-content: center;
    backdrop-filter: blur(4px);
}
.modal-content {
    background: var(--sys-surface-container-low);
    width: 85%; max-height: 70vh; border-radius: 24px;
    padding: 24px; display: flex; flex-direction: column;
}
.modal-title { font-size: 18px; font-weight: 700; margin-bottom: 16px; text-align: center; color: var(--sys-on-surface); }
.device-list { max-height: 50vh; margin-bottom: 16px; }
.empty-tip { padding: 40px 0; text-align: center; color: var(--sys-on-surface-variant); font-size: 14px; }
.loading-spinner {
    width: 24px; height: 24px; border: 3px solid var(--sys-primary);
    border-top-color: transparent; border-radius: 50%;
    margin: 0 auto 16px; animation: spin 1s linear infinite;
}
.device-item {
    background: var(--sys-surface-container);
    padding: 16px; border-radius: 12px; margin-bottom: 12px;
    display: flex; justify-content: space-between; align-items: center;
}
.device-info { display: flex; flex-direction: column; gap: 4px; }
.device-name-text { font-size: 16px; font-weight: 600; color: var(--sys-on-surface); }
.device-id-text { font-size: 12px; color: var(--sys-on-surface-variant); }
.device-action {
    background: var(--sys-primary); color: #fff;
    padding: 6px 12px; border-radius: 100px; font-size: 12px; font-weight: 600;
}
.modal-footer { text-align: center; border-top: 1px solid var(--sys-outline-variant); padding-top: 16px; }
.cancel-btn { color: var(--sys-on-surface-variant); font-size: 16px; padding: 8px; }

@keyframes spin { to { transform: rotate(360deg); } }
@keyframes pulse { 0% { opacity: 1; } 50% { opacity: 0.4; } 100% { opacity: 1; } }
</style>