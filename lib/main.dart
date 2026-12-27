// lib/main.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'services/staff_pin_vault.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:path_provider/path_provider.dart';
import 'services/whatsapp_bill_share_service.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:ota_update/ota_update.dart';
import 'package:url_launcher/url_launcher.dart';

// Models aur Screen Files
import 'models/restaurant_profile_model.dart';
import 'screens/admin/counter_sale_screen.dart';
import 'screens/admin/restaurant_settings_screen.dart';
import 'screens/admin/daily_expense_screen.dart';
import 'screens/waiter/waiter_menu_order_view.dart';
import 'screens/admin/counter_report_screen.dart';
import 'Data/Menu_data_source.dart';
import 'receipt_generator.dart';

// Advanced ERP, QR aur Learning Modules
import 'screens/admin/partner_ledger_screen.dart';
import 'screens/admin/star_waiter_screen.dart';
import 'screens/admin/vendor_ration_screen.dart';
import 'screens/admin/qr_table_generator_screen.dart';
import 'services/kitchen_learning_service.dart';
import 'services/usb_printer_service.dart';
import 'services/offline_database.dart';
import 'services/line_json_protocol.dart';
import 'services/lan_client_authorization.dart';

const String supabaseUrl = "https://hbewnquphiwvxaxittrl.supabase.co";
const String supabaseKey = "sb_publishable_HA1-PBV55kEZet2GG_IBdg_HjUzfOxf";

const int currentAppVersionCode = 6;
const int tcpServerPort = 4040;
const int udpDiscoveryPort = 4042;

// =========================================================================
// 1. Non-Blocking Voice Service
// =========================================================================
class VoiceService {
  static final FlutterTts _tts = FlutterTts();
  static bool _isInit = false;

  static Future<void> init() async {
    if (_isInit) return;
    try {
      await _tts.setLanguage("hi-IN");
      await _tts.setPitch(1.0);
      await _tts.setSpeechRate(0.32);
      _isInit = true;
    } catch (_) {}
  }

  static Future<void> speak(String text) async {
    try {
      if (!_isInit) await init();
      await _tts.stop();
      await _tts.speak(text);
    } catch (_) {}
  }
}

Future<void> checkForAppUpdates(BuildContext context) async {
  try {
    final response = await http
        .get(Uri.parse(
            'https://govindaala.github.io/hotel_app/app_config.json?t=${DateTime.now().millisecondsSinceEpoch}'))
        .timeout(const Duration(seconds: 4));

    if (response.statusCode != 200) return;

    final config = jsonDecode(response.body);
    final int latestVersionCode = config['version_code'] ?? 1;
    final String apkUrl = config['apk_url'] ?? '';
    final String updateMsg = config['update_message'] ??
        'होटल POS का नया वर्शन उपलब्ध है! कृपया अपडेट करें।';

    if (latestVersionCode > currentAppVersionCode &&
        apkUrl.isNotEmpty &&
        context.mounted) {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          String downloadProgress = "0";
          bool isDownloading = false;

          return StatefulBuilder(
            builder: (dialogCtx, setDState) {
              return AlertDialog(
                title: const Row(
                  children: [
                    Icon(Icons.system_update, color: Colors.blueAccent),
                    SizedBox(width: 8),
                    Text('ऐप अपडेट उपलब्ध है',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  ],
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(updateMsg, style: const TextStyle(fontSize: 14)),
                    const SizedBox(height: 16),
                    if (isDownloading) ...[
                      LinearProgressIndicator(
                          value: (double.tryParse(downloadProgress) ?? 0) / 100),
                      const SizedBox(height: 10),
                      Text('डाउनलोड हो रहा है: $downloadProgress%',
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                    ]
                  ],
                ),
                actions: [
                  if (!isDownloading) ...[
                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('बाद में')),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: Colors.blueAccent),
                      onPressed: () {
                        setDState(() => isDownloading = true);
                        try {
                          OtaUpdate()
                              .execute(apkUrl, destinationFilename: 'aala_pos.apk')
                              .listen((OtaEvent event) {
                            if (event.status == OtaStatus.DOWNLOADING) {
                              setDState(() => downloadProgress = event.value ?? "0");
                            } else if (event.status == OtaStatus.INSTALLING) {
                              Navigator.pop(ctx);
                            }
                          }, onError: (_) => setDState(() => isDownloading = false));
                        } catch (_) {
                          setDState(() => isDownloading = false);
                        }
                      },
                      child: const Text('अपडेट करें', style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ],
              );
            },
          );
        },
      );
    }
  } catch (_) {}
}

final List<Map<String, dynamic>> defaultHotelMenu = kRestaurantMenu
    .map((m) => {
          'id': m.id,
          'name': m.name,
          'price': m.price,
          'cat': m.category,
          'available': m.isAvailable,
        })
    .toList();

// =========================================================================
// 2. Main Entry Point - 1 Second Fast Startup
// =========================================================================
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await OfflineDatabase.instance.database;
  } catch (error) {
    debugPrint('Local transaction database unavailable: $error');
  }

  final prefsFuture = SharedPreferences.getInstance();
  await Future.wait<void>([
    Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey)
        .then<void>((_) {})
        .catchError((Object error) {
          debugPrint('Supabase initialization unavailable; continuing in local mode: $error');
        }),
    prefsFuture.then<void>((_) {}),
  ]);

  unawaited(VoiceService.init());

  final prefs = await prefsFuture;
  try {
    await StaffPinVault.instance.migrateLegacyPreferences(prefs);
  } catch (error) {
    debugPrint('Secure PIN migration could not finish; cached staff login will fail closed: $error');
  }
  final bool isLoggedIn = prefs.getBool('is_logged_in') ?? false;
  final String savedRole = prefs.getString('saved_role') ?? '';
  final String savedStoreCode = prefs.getString('saved_store_code') ?? '111';
  final String savedStaffId = prefs.getString('saved_staff_id') ?? '';
  String savedStaffPin = '';
  try {
    savedStaffPin = await StaffPinVault.instance.readStaffPin(savedStoreCode, savedStaffId) ?? '';
  } catch (error) {
    debugPrint('Secure staff PIN unavailable; requiring a fresh login: $error');
  }
  final String savedHotelName = prefs.getString('saved_hotel_name') ?? 'होटल';
  final int savedTables = prefs.getInt('saved_tables') ?? 10;
  final String savedPartnerId = prefs.getString('saved_active_partner_id') ?? 'P1';
  final String savedPartnerName = prefs.getString('saved_active_partner_name') ?? 'पार्टनर';

  Widget initialScreen = const AppGateway();
  if (isLoggedIn) {
    if (savedRole == 'counter') {
      initialScreen = FullCounterApp(
        storeCode: savedStoreCode,
        hotelName: savedHotelName,
        tables: savedTables,
        activePartnerId: savedPartnerId,
        activePartnerName: savedPartnerName,
      );
    } else if (savedRole == 'waiter' && savedStaffPin.isNotEmpty) {
      initialScreen = FullWaiterApp(
        storeCode: savedStoreCode,
        tables: savedTables,
        staffId: savedStaffId,
        staffPin: savedStaffPin,
      );
    } else if (savedRole == 'cook' && savedStaffPin.isNotEmpty) {
      initialScreen = FullCookApp(
        storeCode: savedStoreCode,
        staffId: savedStaffId,
        staffPin: savedStaffPin,
      );
    }
  }

  runApp(MaterialApp(
    home: initialScreen,
    debugShowCheckedModeBanner: false,
  ));
}

// =========================================================================
// 3. App Gateway
// =========================================================================
class AppGateway extends StatefulWidget {
  const AppGateway({super.key});
  @override
  State<AppGateway> createState() => _AppGatewayState();
}

class _AppGatewayState extends State<AppGateway> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => checkForAppUpdates(context));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        title: const Text('AALA POS सिस्टम',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF0F172A),
        centerTitle: true,
      ),
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _roleCard(context, '🖥️ मास्टर / ओनर (डबल लॉक)',
                'बिलिंग, मेन्यू, पार्टनर लेज़र व QR ऑर्डर', const Color(0xFF0F172A), 'counter'),
            const SizedBox(height: 18),
            _roleCard(context, '📱 वेटर मोड',
                'टेबल ऑर्डर, री-ऑर्डर व KOT', const Color(0xFFEA580C), 'waiter'),
            const SizedBox(height: 18),
            _roleCard(context, '👨‍🍳 कुक मोड (KDS)',
                'किचन KOT, राशन मांग व सेल्फ-लर्निंग', const Color(0xFF0D9488), 'cook'),
          ],
        ),
      ),
    );
  }

  Widget _roleCard(BuildContext ctx, String title, String sub, Color col, String role) {
    return InkWell(
      onTap: () => Navigator.push(
          ctx, MaterialPageRoute(builder: (_) => StaffAuthScreen(role: role))),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(16)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(sub, style: const TextStyle(color: Colors.white70, fontSize: 13)),
        ]),
      ),
    );
  }
}

// =========================================================================
// 4. Staff Auth Screen (Double Lock Login)
// =========================================================================
class StaffAuthScreen extends StatefulWidget {
  final String role;
  const StaffAuthScreen({super.key, required this.role});
  @override
  State<StaffAuthScreen> createState() => _StaffAuthScreenState();
}

class _StaffAuthScreenState extends State<StaffAuthScreen> {
  final _codeCtrl = TextEditingController(text: '111');
  final _storePinCtrl = TextEditingController();
  final _partnerPinCtrl = TextEditingController();
  final _idCtrl = TextEditingController();
  bool _loading = false;

  RawDatagramSocket? _discoverySocket;
  String _discoveredMasterIp = '';
  bool _masterFound = false;

  @override
  void initState() {
    super.initState();
    _startUdpDiscovery();
  }

  @override
  void dispose() {
    _discoverySocket?.close();
    _codeCtrl.dispose();
    _storePinCtrl.dispose();
    _partnerPinCtrl.dispose();
    _idCtrl.dispose();
    super.dispose();
  }

  void _startUdpDiscovery() async {
    try {
      _discoverySocket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4, udpDiscoveryPort,
          reuseAddress: true, reusePort: true);
      _discoverySocket?.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = _discoverySocket?.receive();
          if (datagram != null) {
            try {
              final payload = utf8.decode(datagram.data);
              final data = jsonDecode(payload);
              if (data['app'] == 'AALA_POS' && mounted) {
                final String sCode = data['store_code'] ?? '';
                final String mIp = data['master_ip'] ?? '';
                setState(() {
                  _discoveredMasterIp = mIp;
                            _masterFound = true;
                  if (_codeCtrl.text.isEmpty || _codeCtrl.text == '111') {
                    _codeCtrl.text = sCode;
                  }
                });
              }
            } catch (_) {}
          }
        }
      });
    } catch (_) {}
  }

  void _verify() async {
    final code = _codeCtrl.text.trim().toUpperCase();
    final prefs = await SharedPreferences.getInstance();

    if (code.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('कृपया स्टोर कोड दर्ज करें!')));
      return;
    }

    if (widget.role == 'counter') {
      final storePin = _storePinCtrl.text.trim();
      final partnerPin = _partnerPinCtrl.text.trim();

      if (storePin.isEmpty || partnerPin.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('कृपया स्टोर पिन और पार्टनर पिन दोनों भरें!')));
        return;
      }

      setState(() => _loading = true);

      try {
        final restoRes = await Supabase.instance.client
            .from('restaurants')
            .select('*')
            .eq('store_code', code)
            .maybeSingle();

        final cachedMasterPin = await StaffPinVault.instance.readMasterPin(code);
        final bool isStorePinValid = (restoRes != null &&
                (restoRes['master_pin'] == storePin || restoRes['pin'] == storePin)) ||
            (cachedMasterPin == storePin);

        if (!isStorePinValid) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('❌ ताला 1 विफल: गलत स्टोर कोड या स्टोर मास्टर पिन!')));
          return;
        }

        final partnerRes = await Supabase.instance.client
            .from('restaurant_partners')
            .select('*')
            .eq('store_code', code)
            .eq('login_pin', partnerPin)
            .eq('is_active', true)
            .maybeSingle();

        String activePartnerId = 'P1';
        String activePartnerName = 'पार्टनर';

        if (partnerRes != null) {
          activePartnerId = partnerRes['partner_id'] ?? 'P1';
          activePartnerName = partnerRes['partner_name'] ?? 'पार्टनर';
        } else if (partnerPin == storePin) {
          activePartnerId = 'SUPER_ADMIN';
          activePartnerName = 'मास्टर एडमिन';
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('❌ ताला 2 विफल: अमान्य पार्टनर पिन!')));
          return;
        }

        await StaffPinVault.instance.writeMasterPin(code, storePin);
        await prefs.setBool('is_logged_in', true);
        await prefs.setString('saved_role', 'counter');
        await prefs.setString('saved_store_code', code);
        await prefs.setString('saved_hotel_name', restoRes?['name'] ?? 'होटल');
        await prefs.setInt('saved_tables', restoRes?['total_tables'] ?? 10);

        await prefs.setString('saved_active_partner_id', activePartnerId);
        await prefs.setString('saved_active_partner_name', activePartnerName);

        VoiceService.speak("होटल लॉगिन सफल। स्वागत है $activePartnerName");

        if (mounted) {
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute(
              builder: (_) => FullCounterApp(
                storeCode: code,
                hotelName: restoRes?['name'] ?? 'होटल',
                tables: restoRes?['total_tables'] ?? 10,
                activePartnerId: activePartnerId,
                activePartnerName: activePartnerName,
              ),
            ),
            (r) => false,
          );
        }
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('त्रुटि: $e')));
      } finally {
        if (mounted) setState(() => _loading = false);
      }
      return;
    }

    final staffId = _idCtrl.text.trim();
    final pin = _partnerPinCtrl.text.trim();

    if (staffId.isEmpty || pin.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('कृपया स्टाफ़ ID और पिन दोनों भरें!')));
      return;
    }

    setState(() => _loading = true);

    final String targetIp = _discoveredMasterIp.isNotEmpty
        ? _discoveredMasterIp
        : (prefs.getString('saved_counter_ip') ?? '192.168.43.1');

    bool authSuccess = false;
    int tableCount = 10;

    try {
      final socket = await Socket.connect(
        targetIp,
        tcpServerPort,
        timeout: const Duration(milliseconds: 1500),
      );
      authSuccess = await LanClientAuthorization.authenticateSocket(
        socket: socket,
        storeCode: code,
        role: widget.role,
        staffId: staffId,
        pin: pin,
        onAuthResult: (result) {
          tableCount = (result['tables'] as num?)?.toInt() ?? 10;
        },
      );
      await socket.close();
    } catch (_) {
      authSuccess = false;
    }

    if (!authSuccess) {
      try {
        final res = await Supabase.instance.client
            .from('hotel_staff')
            .select()
            .eq('store_code', code)
            .eq('staff_id', staffId)
            .eq('pin', pin)
            .eq('role', widget.role)
            .maybeSingle();
        if (res != null) authSuccess = true;
      } catch (_) {}

      try {
        final cachedStaffPin = await StaffPinVault.instance.readStaffPin(code, staffId);
        if (cachedStaffPin == pin) authSuccess = true;
      } catch (error) {
        debugPrint('Secure staff PIN unavailable for offline login: $error');
      }
    }

    if (authSuccess) {
      var pinStoredSecurely = true;
      try {
        await StaffPinVault.instance.writeStaffPin(code, staffId, pin);
      } catch (error) {
        pinStoredSecurely = false;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('PIN सुरक्षित सेव नहीं हुआ; अगली बार फिर लॉगिन करना होगा।'),
            ),
          );
        }
        debugPrint('Staff PIN secure write failed; persistent login disabled: $error');
      }
      await prefs.setBool('is_logged_in', pinStoredSecurely);
      await prefs.setString('saved_role', widget.role);
      await prefs.setString('saved_store_code', code);
      await prefs.setString('saved_staff_id', staffId);
      await prefs.setInt('saved_tables', tableCount);
      await prefs.setString('saved_counter_ip', targetIp);

      if (mounted) {
        if (widget.role == 'waiter') {
          Navigator.pushAndRemoveUntil(
              context,
              MaterialPageRoute(
                  builder: (_) => FullWaiterApp(
                    storeCode: code,
                    tables: tableCount,
                    staffId: staffId,
                    staffPin: pin,
                  )),
              (r) => false);
        } else {
          Navigator.pushAndRemoveUntil(
              context,
              MaterialPageRoute(
                builder: (_) => FullCookApp(
                  storeCode: code,
                  staffId: staffId,
                  staffPin: pin,
                ),
              ),
              (r) => false);
        }
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('स्टाफ ID या पिन गलत है!')));
      }
    }

    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final bool isCounter = widget.role == 'counter';

    return Scaffold(
      appBar: AppBar(
        title: Text(isCounter ? 'काउंटर मास्टर लॉगिन' : '${widget.role} लॉगिन',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF0F172A),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          children: [
            if (!isCounter)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _masterFound ? const Color(0xFFECFDF5) : const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _masterFound ? Colors.green : Colors.grey.shade400),
                ),
                child: Row(
                  children: [
                    Icon(_masterFound ? Icons.wifi_tethering : Icons.wifi_off,
                        color: _masterFound ? Colors.green : Colors.grey, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _masterFound ? '🟢 काउंटर कनेक्टेड: $_discoveredMasterIp' : '⚪ वाई-फ़ाई हॉटस्पॉट स्कैन...',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: _masterFound ? Colors.green.shade900 : Colors.grey.shade700),
                      ),
                    ),
                  ],
                ),
              ),

            TextField(
              controller: _codeCtrl,
              decoration: const InputDecoration(
                labelText: 'स्टोर कोड (Store Code)',
                hintText: 'उदा. 111',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.store),
              ),
            ),
            const SizedBox(height: 16),

            if (isCounter) ...[
              TextField(
                controller: _storePinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: '🔒 ताला 1: स्टोर मास्टर पिन (साझा पिन)',
                  hintText: 'उदा. 9999',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.domain_verification),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _partnerPinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: '👤 ताला 2: व्यक्तिगत पार्टनर पिन',
                  hintText: 'उदा. 1212 (गोविंद) / 1580 (राहुल)',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.badge),
                ),
              ),
            ],

            if (!isCounter) ...[
              TextField(
                controller: _idCtrl,
                decoration: const InputDecoration(
                  labelText: 'स्टाफ ID (उदा. W1, C1)',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.badge_outlined),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _partnerPinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: '4-अंक स्टाफ पिन',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.lock_outline),
                ),
              ),
            ],

            const SizedBox(height: 24),
            _loading
                ? const CircularProgressIndicator()
                : ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0F172A),
                      minimumSize: const Size.fromHeight(50),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: _verify,
                    child: const Text('प्रवेश करें (डबल लॉक अनलॉक)',
                        style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
                  ),
          ],
        ),
      ),
    );
  }
}

// =========================================================================
// 5. Full Counter App (Permanent Supabase Menu Sync & Dynamic Incentive)
// =========================================================================
class FullCounterApp extends StatefulWidget {
  final String storeCode, hotelName;
  final int tables;
  final String activePartnerId;
  final String activePartnerName;

  const FullCounterApp({
    super.key,
    required this.storeCode,
    required this.hotelName,
    required this.tables,
    required this.activePartnerId,
    required this.activePartnerName,
  });

  @override
  State<FullCounterApp> createState() => _FullCounterAppState();
}

class _FullCounterAppState extends State<FullCounterApp> {
  int _currentTab = 0;
  String localIp = 'IP ढूँढ रहा है...';
  ServerSocket? server;
  final List<Socket> connectedClients = [];

  late String _currentPartnerId;
  late String _currentPartnerName;

  bool _isIncentiveActive = false;
  double _incentivePct = 1.0;

  RawDatagramSocket? _udpBeaconSocket;
  Timer? _udpBeaconTimer;
  List<Map<String, dynamic>> _staffCache = [];
  final LanAuthRateLimiter _lanAuthRateLimiter = LanAuthRateLimiter();

  List<Map<String, dynamic>> hotelMenu = [];
  Map<int, List<Map<String, dynamic>>> activeOrders = {};
  Map<int, String> tableStateMap = {};
  Map<int, String> tableWaiterMap = {};
  List<Map<String, dynamic>> rationDemands = [];
  final Set<int> _spokenBillTables = {};
  Timer? _cloudSyncTimer;

  bool _isPrinterConnected = false;
  RestaurantProfileModel? _restoProfile;

  Map<int, List<Map<String, dynamic>>> parcelOrders = {};
  int _parcelSeq = 1;

  double todayCashTotal = 0.0;
  double todayBankTotal = 0.0;
  double todayExpensesTotal = 0.0;

  List<Map<String, dynamic>> pendingQrOrders = [];
  RealtimeChannel? _qrOrderChannel;

  @override
  void initState() {
    super.initState();
    _currentPartnerId = widget.activePartnerId;
    _currentPartnerName = widget.activePartnerName;

    _loadMenu();
    _loadRestoProfile();
    unawaited(
      _loadStaffCache()
          .catchError((Object error) {
            debugPrint('Staff cache load failed; using cached staff: $error');
          })
          .then((_) {
            if (mounted) _startLocalSocketServer();
          }),
    );
    _startUdpBeacon();
    _syncMasterData();
    _fetchDailyBalances();
    _checkPrinterStatus();
    _listenToLiveQrOrders();

    _cloudSyncTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      _syncMasterData();
      _fetchDailyBalances();
    });

    WidgetsBinding.instance.addPostFrameCallback((_) => checkForAppUpdates(context));
  }

  @override
  void dispose() {
    _qrOrderChannel?.unsubscribe();
    _udpBeaconTimer?.cancel();
    _udpBeaconSocket?.close();
    _cloudSyncTimer?.cancel();
    server?.close();
    super.dispose();
  }

  // Supabase Cloud Menu Sync
  Future<void> _syncMenuToCloud() async {
    final prefs = await SharedPreferences.getInstance();
    final pendingKey = 'menu_sync_pending_${widget.storeCode}';
    if (hotelMenu.isEmpty) {
      await prefs.setBool(pendingKey, false);
      return;
    }
    final uuidPattern = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    final masterRows = hotelMenu.where((item) =>
      uuidPattern.hasMatch(item['id']?.toString() ?? '')
    ).map((item) => {
      'store_code': widget.storeCode,
      'item_id': item['id'].toString(),
      'custom_name': item['name'] ?? '',
      'custom_price': (item['price'] as num?)?.toDouble() ?? 0.0,
      'is_available': item['available'] != false,
    }).toList();
    final customRows = hotelMenu.where((item) =>
      !uuidPattern.hasMatch(item['id']?.toString() ?? '')
    ).map((item) => {
      'store_code': widget.storeCode,
      'item_id': item['id'].toString(),
      'name': item['name'] ?? '',
      'price': (item['price'] as num?)?.toDouble() ?? 0.0,
      'category': item['cat'] ?? 'General',
      'is_available': item['available'] != false,
    }).toList();
    try {
      if (masterRows.isNotEmpty) {
        await Supabase.instance.client.from('store_menu_custom')
            .upsert(masterRows, onConflict: 'store_code,item_id');
      }
      if (customRows.isNotEmpty) {
        await Supabase.instance.client.from('store_custom_menu_items')
            .upsert(customRows, onConflict: 'store_code,item_id');
      }
      await prefs.setBool(pendingKey, false);
    } catch (error) {
      await prefs.setBool(pendingKey, true);
      debugPrint('Store menu cloud sync failed; local copy retained: $error');
    }
  }

  void _loadMenu() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('saved_menu_${widget.storeCode}');
    if (saved != null) {
      setState(() => hotelMenu = List<Map<String, dynamic>>.from(jsonDecode(saved)));
    } else {
      setState(() => hotelMenu = List.from(defaultHotelMenu));
      await prefs.setString('saved_menu_${widget.storeCode}', jsonEncode(hotelMenu));
    }
    final localMenu = List<Map<String, dynamic>>.from(hotelMenu);
    final pendingKey = 'menu_sync_pending_${widget.storeCode}';
    final hasPendingLocalChanges = prefs.getBool(pendingKey) ?? false;

    try {
      final res = await Supabase.instance.client
          .from('menu_items')
          .select('*')
          .eq('store_code', widget.storeCode);
      if (res.isNotEmpty) {
        final cloudMenu = res.map((item) => {
          'id': item['item_id'] ?? item['id'].toString(),
          'name': item['name'] ?? '',
          'price': (item['price'] as num?)?.toDouble() ?? 0.0,
          'cat': item['category'] ?? 'General',
          'available': item['is_available'] ?? true,
        }).toList();

        if (hasPendingLocalChanges) {
          final localById = {
            for (final item in localMenu) item['id'].toString(): item,
          };
          final cloudIds = cloudMenu.map((item) => item['id'].toString()).toSet();
          final mergedMenu = cloudMenu.map((cloudItem) {
            final localItem = localById[cloudItem['id'].toString()];
            return localItem == null ? cloudItem : {...cloudItem, ...localItem};
          }).toList();

          for (final localItem in localMenu) {
            if (!cloudIds.contains(localItem['id'].toString())) {
              mergedMenu.add(localItem);
            }
          }
          setState(() => hotelMenu = List<Map<String, dynamic>>.from(mergedMenu));
          await prefs.setString('saved_menu_${widget.storeCode}', jsonEncode(hotelMenu));
          await _syncMenuToCloud();
        } else {
          setState(() => hotelMenu = List<Map<String, dynamic>>.from(cloudMenu));
          await prefs.setString('saved_menu_${widget.storeCode}', jsonEncode(hotelMenu));
        }
      } else {
        await _syncMenuToCloud();
      }
      final customRows = await Supabase.instance.client
          .from('store_custom_menu_items')
          .select('item_id, name, price, category, is_available')
          .eq('store_code', widget.storeCode);
      final cloudCustomMenu = customRows.map((item) => <String, dynamic>{
        'id': item['item_id'].toString(),
        'name': item['name'] ?? '',
        'price': (item['price'] as num?)?.toDouble() ?? 0.0,
        'cat': item['category'] ?? 'General',
        'available': item['is_available'] ?? true,
      }).toList();
      if (cloudCustomMenu.isNotEmpty) {
        final currentById = {
          for (final item in hotelMenu) item['id'].toString(): item,
        };
        final merged = List<Map<String, dynamic>>.from(hotelMenu);
        for (final cloudItem in cloudCustomMenu) {
          final localItem = currentById[cloudItem['id'].toString()];
          final resolved = hasPendingLocalChanges && localItem != null
              ? {...cloudItem, ...localItem}
              : cloudItem;
          final index = merged.indexWhere(
            (item) => item['id'].toString() == cloudItem['id'].toString(),
          );
          if (index >= 0) { merged[index] = resolved; } else { merged.add(resolved); }
        }
        if (mounted) setState(() => hotelMenu = merged);
        await prefs.setString('saved_menu_${widget.storeCode}', jsonEncode(merged));
      }
    } catch (error) {
      await prefs.setBool(pendingKey, true);
      debugPrint('Cloud menu unavailable; using saved local menu: $error');
    }
  }

  void _saveMenu() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('saved_menu_${widget.storeCode}', jsonEncode(hotelMenu));
    _broadcastLocal({'type': 'MENU_DATA', 'menu': hotelMenu});
    await _syncMenuToCloud();
  }

  Future<void> _syncPendingOfflineOperations() async {
    try {
      final pending = await OfflineDatabase.instance.pending(widget.storeCode);
      for (final operation in pending) {
        try {
          final entity = operation['entity']?.toString();
          final payload = Map<String, dynamic>.from(
            jsonDecode(operation['payload'].toString()) as Map,
          );
          if (entity == 'hotel_kots') {
            await Supabase.instance.client
                .from('hotel_kots')
                .upsert(payload, onConflict: 'id')
                .select('id')
                .single();
            await OfflineDatabase.instance.markSynced(operation['id'].toString());
          } else if (entity == 'hotel_kots_update') {
            final updatedRows = await Supabase.instance.client
                .from('hotel_kots')
                .update({
                  'status': payload['status'],
                  'ready_at': payload['status'] == 'ready' ? payload['ready_at'] : null,
                  'actual_prep_minutes': payload['status'] == 'ready'
                      ? payload['actual_prep_minutes']
                      : null,
                })
                .eq('id', payload['id'])
                .select('id');
            if ((updatedRows as List).isEmpty) {
              throw StateError('KOT ${payload['id']} नहीं मिला; ऑफलाइन अपडेट कतार में रखा गया।');
            }
            await OfflineDatabase.instance.markSynced(operation['id'].toString());
          } else if (entity == 'counter_inventory_update') {
            final updatedRows = await Supabase.instance.client
                .from('counter_inventory')
                .update({'stock_qty': payload['stock_qty']})
                .eq('id', payload['id'])
                .select('id');
            if ((updatedRows as List).isEmpty) {
              throw StateError('काउंटर स्टॉक आइटम ${payload['id']} नहीं मिला; अपडेट कतार में रखा गया।');
            }
            await OfflineDatabase.instance.markSynced(operation['id'].toString());
          } else {
            throw StateError('अज्ञात ऑफलाइन ऑपरेशन: $entity; रिकॉर्ड कतार में सुरक्षित रखा गया।');
          }
        } catch (error) {
          await OfflineDatabase.instance.recordFailure(operation['id'].toString(), error);
          debugPrint('Offline operation sync deferred: $error');
        }
      }
    } catch (error) {
      debugPrint('Offline queue read failed: $error');
    }
  }

  // Master Data Sync Method (KOTs aur Ration Demands Sync)
  void _syncMasterData() async {
    await _syncPendingOfflineOperations();
    try {
      final tenDaysAgo = DateTime.now().subtract(const Duration(days: 10)).toIso8601String();
      final res = await Supabase.instance.client
          .from('ration_demands')
          .select()
          .eq('store_code', widget.storeCode)
          .gte('created_at', tenDaysAgo)
          .order('created_at', ascending: false);
      if (mounted) {
        setState(() => rationDemands = List<Map<String, dynamic>>.from(res));
      }
    } catch (_) {}

    try {
      final kots = await Supabase.instance.client
          .from('hotel_kots')
          .select()
          .eq('store_code', widget.storeCode)
          .neq('status', 'settled');

      if (mounted) {
        for (var k in kots) {
          int tbl = k['table_no'] ?? 0;
          String st = k['status'] ?? 'pending';

          if (k['waiter_id'] != null) {
            tableWaiterMap[tbl] = k['waiter_id'].toString();
          }

          dynamic rawItems = k['items'];
          List itemsList = (rawItems is List) ? rawItems : [];
          if (rawItems is String) {
            try { itemsList = jsonDecode(rawItems); } catch (_) {}
          }

          if (tbl >= 900) {
            parcelOrders.putIfAbsent(tbl, () => []);
            if (parcelOrders[tbl]!.isEmpty) {
              parcelOrders[tbl] = List<Map<String, dynamic>>.from(itemsList);
            }
          } else if (tbl > 0) {
            activeOrders.putIfAbsent(tbl, () => []);
            if (activeOrders[tbl]!.isEmpty) {
              activeOrders[tbl] = List<Map<String, dynamic>>.from(itemsList);
            }
            if (st == 'bill_ready') {
              tableStateMap[tbl] = 'bill_ready';
            } else if (st == 'ready') {
              tableStateMap[tbl] = 'ready';
            } else if (!tableStateMap.containsKey(tbl)) {
              tableStateMap[tbl] = 'running';
            }

            if (st == 'bill_ready' && !_spokenBillTables.contains(tbl)) {
              _spokenBillTables.add(tbl);
              VoiceService.speak("टेबल $tbl का बिल तैयार है");
            }
          }
        }
        setState(() {});
      }
    } catch (_) {}
  }

  void _toggleIncentiveOffer(bool isEnabled) {
    setState(() => _isIncentiveActive = isEnabled);
    _broadcastLocal({
      'type': 'INCENTIVE_UPDATE',
      'active': isEnabled,
      'pct': _incentivePct,
    });
    VoiceService.speak(isEnabled
        ? "वेटर इंसेंटिव ऑफर चालू कर दिया गया है"
        : "वेटर इंसेंटिव ऑफर बंद कर दिया गया है");
  }

  void _listenToLiveQrOrders() {
    try {
      _qrOrderChannel = Supabase.instance.client
          .channel('public:qr_orders')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'qr_orders',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'store_code',
              value: widget.storeCode,
            ),
            callback: (payload) {
              final newRecord = payload.newRecord;
              final orderId = newRecord['id']?.toString();
              if (orderId == null || !mounted) return;
              if (newRecord['status'] == 'PENDING_APPROVAL') {
                setState(() {
                  pendingQrOrders.removeWhere((order) => order['id'].toString() == orderId);
                  pendingQrOrders.insert(0, newRecord);
                });
                final int tbl = newRecord['table_no'] ?? 0;
                VoiceService.speak("टेबल $tbl से नया ऑनलाइन QR ऑर्डर आया है");
              } else {
                setState(() => pendingQrOrders.removeWhere((order) => order['id'].toString() == orderId));
              }
            },
          )
          .subscribe();

      _fetchPendingQrOrders();
    } catch (_) {}
  }

  Future<void> _fetchPendingQrOrders() async {
    try {
      final res = await Supabase.instance.client
          .from('qr_orders')
          .select('*')
          .eq('store_code', widget.storeCode)
          .eq('status', 'PENDING_APPROVAL')
          .order('created_at', ascending: false);

      if (mounted) {
        setState(() => pendingQrOrders = List<Map<String, dynamic>>.from(res));
      }
    } catch (_) {}
  }

  void _openPendingQrOrdersSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (c, setSheetState) {
          return Container(
            height: MediaQuery.of(context).size.height * 0.75,
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('🔔 पेंडिंग ग्राहक QR ऑर्डर्स',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                  ],
                ),
                const Divider(),
                if (pendingQrOrders.isEmpty)
                  const Expanded(child: Center(child: Text('कोई पेंडिंग QR ऑर्डर नहीं है')))
                else
                  Expanded(
                    child: ListView.builder(
                      itemCount: pendingQrOrders.length,
                      itemBuilder: (context, i) {
                        final ord = pendingQrOrders[i];
                        final int tbl = ord['table_no'] ?? 0;
                        dynamic rawItems = ord['items'];
                        List items = (rawItems is List) ? rawItems : [];
                        if (rawItems is String) {
                          try { items = jsonDecode(rawItems); } catch (_) {}
                        }

                        return Card(
                          margin: const EdgeInsets.only(bottom: 12),
                          elevation: 3,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('Table T-$tbl (QR Order)',
                                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.deepOrange)),
                                    Text('₹${ord['total_amount']}',
                                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.green)),
                                  ],
                                ),
                                const Divider(),
                                ...items.map((it) => Text('• ${it['name']} x ${it['qty']}')),
                                const SizedBox(height: 10),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.amber.shade50,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Text(
                                    'इस QR ऑर्डर की पुष्टि वेटर ऐप से होगी। कन्फर्म होने के बाद ही KOT किचन भेजा जाएगा।',
                                    style: TextStyle(fontWeight: FontWeight.w600, color: Colors.deepOrange),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showPartnerHandoverDialog() {
    final pinCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: const Row(
          children: [
            Icon(Icons.handshake_outlined, color: Colors.indigo),
            SizedBox(width: 8),
            Text('गल्ला हैंडओवर (Partner Switch)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('वर्तमान में लॉगिन: $_currentPartnerName', style: const TextStyle(fontSize: 13, color: Colors.grey)),
            const SizedBox(height: 12),
            TextField(
              controller: pinCtrl,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 4,
              decoration: const InputDecoration(
                labelText: 'आने वाले पार्टनर का 4-अंक पिन दर्ज करें',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.lock),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0F172A)),
            onPressed: () async {
              final enteredPin = pinCtrl.text.trim();
              final res = await Supabase.instance.client
                  .from('restaurant_partners')
                  .select('*')
                  .eq('store_code', widget.storeCode)
                  .eq('login_pin', enteredPin)
                  .eq('is_active', true)
                  .maybeSingle();

              if (res != null) {
                final newName = res['partner_name'] ?? 'Partner';
                final newId = res['partner_id'] ?? 'P';

                final prefs = await SharedPreferences.getInstance();
                await prefs.setString('saved_active_partner_id', newId);
                await prefs.setString('saved_active_partner_name', newName);

                setState(() {
                  _currentPartnerId = newId;
                  _currentPartnerName = newName;
                });

                Navigator.pop(ctx);
                VoiceService.speak("गल्ला हैंडओवर संपन्न। स्वागत है $newName");
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('❌ अमान्य पिन! यह किसी पार्टनर का पिन नहीं है।')));
              }
            },
            child: const Text('हैंडओवर करें', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _openStaffManagementDialog() {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogContext, setDState) {
          final waiters = _staffCache.where((s) => s['role'] == 'waiter').toList();
          final cooks = _staffCache.where((s) => s['role'] == 'cook').toList();

          void openAddStaffDialog() {
            final idCtrl = TextEditingController();
            final nameCtrl = TextEditingController();
            final pinCtrl = TextEditingController();
            String selectedRole = 'waiter';

            showDialog(
              context: dialogContext,
              builder: (addCtx) => StatefulBuilder(
                builder: (addCtx2, setRoleState) => AlertDialog(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  title: const Text('➕ नया स्टाफ़ जोड़ें', style: TextStyle(fontWeight: FontWeight.bold)),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButtonFormField<String>(
                        value: selectedRole,
                        decoration: const InputDecoration(labelText: 'पद (Role)', border: OutlineInputBorder()),
                        items: const [
                          DropdownMenuItem(value: 'waiter', child: Text('📱 वेटर (Waiter)')),
                          DropdownMenuItem(value: 'cook', child: Text('👨‍🍳 कुक (Cook)')),
                        ],
                        onChanged: (val) {
                          if (val != null) setRoleState(() => selectedRole = val);
                        },
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: idCtrl,
                        decoration: InputDecoration(
                          labelText: 'स्टाफ़ ID',
                          hintText: selectedRole == 'waiter' ? 'उदा. W1, W2' : 'उदा. C1, C2',
                          border: const OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: nameCtrl,
                        decoration: const InputDecoration(
                          labelText: 'स्टाफ़ का नाम (उदा. राजू)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: pinCtrl,
                        keyboardType: TextInputType.number,
                        maxLength: 4,
                        decoration: const InputDecoration(
                          labelText: '4-अंक लॉगिन पिन',
                          hintText: 'उदा. 1234',
                          border: OutlineInputBorder(),
                          prefixIcon: Icon(Icons.pin),
                        ),
                      ),
                    ],
                  ),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(addCtx), child: const Text('रद्द')),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0F172A)),
                      onPressed: () async {
                        final sId = idCtrl.text.trim().toUpperCase();
                        final sName = nameCtrl.text.trim();
                        final sPin = pinCtrl.text.trim();

                        if (sId.isEmpty || sPin.length != 4) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('कृपया सही ID और 4-अंक पिन दर्ज करें!')),
                          );
                          return;
                        }

                        final newStaff = {
                          'store_code': widget.storeCode,
                          'staff_id': sId,
                          'name': sName.isNotEmpty ? sName : sId,
                          'role': selectedRole,
                          'pin': sPin,
                          'is_active': true,
                        };

                        try {
                          await Supabase.instance.client.from('hotel_staff').upsert(
                            newStaff,
                            onConflict: 'store_code,staff_id',
                          );

                          await StaffPinVault.instance.writeStaffPin(widget.storeCode, sId, sPin);
                          setState(() {
                            _staffCache.removeWhere((s) => s['staff_id'] == sId);
                            _staffCache.add(newStaff);
                          });

                          final prefs = await SharedPreferences.getInstance();
                          await StaffPinVault.instance.persistStaffCache(prefs, widget.storeCode, _staffCache);

                          setDState(() {});
                          Navigator.pop(addCtx);

                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('✅ $sId ($selectedRole) जुड़ गया!'), backgroundColor: Colors.green),
                          );
                        } catch (e) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('एरर: $e')));
                        }
                      },
                      child: const Text('सेव करें', style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ),
              ),
            );
          }

          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            title: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(Icons.badge_outlined, color: Colors.blueAccent),
                    SizedBox(width: 8),
                    Text('स्टाफ़ ID व पिन', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  ],
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0F172A),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  ),
                  icon: const Icon(Icons.add, color: Colors.white, size: 16),
                  label: const Text('नया ID', style: TextStyle(color: Colors.white, fontSize: 12)),
                  onPressed: openAddStaffDialog,
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              height: 380,
              child: _staffCache.isEmpty
                  ? const Center(child: Text('कोई स्टाफ़ नहीं है। "+ नया ID" दबाकर जोड़ें।', style: TextStyle(color: Colors.grey)))
                  : ListView(
                      children: [
                        if (waiters.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 4),
                            child: Text('📱 वेटर स्टाफ़ (Waiters):', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.orange)),
                          ),
                          ...waiters.map((w) => Card(
                                margin: const EdgeInsets.only(bottom: 6),
                                child: ListTile(
                                  leading: const CircleAvatar(backgroundColor: Colors.orange, child: Icon(Icons.person, color: Colors.white, size: 18)),
                                  title: Text('${w['name']} (${w['staff_id']})', style: const TextStyle(fontWeight: FontWeight.bold)),
                                  subtitle: const Text('लॉगिन पिन: •••• (सुरक्षा हेतु छिपाया गया)'),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                                    onPressed: () async {
                                      try {
                                        await Supabase.instance.client
                                            .from('hotel_staff')
                                            .delete()
                                            .eq('store_code', widget.storeCode)
                                            .eq('staff_id', w['staff_id']);

                                        await StaffPinVault.instance.deleteStaffPin(widget.storeCode, w['staff_id'].toString());
                                        setState(() {
                                          _staffCache.removeWhere((s) => s['staff_id'] == w['staff_id']);
                                        });

                                        final prefs = await SharedPreferences.getInstance();
                                        await StaffPinVault.instance.persistStaffCache(prefs, widget.storeCode, _staffCache);
                                        setDState(() {});
                                      } catch (_) {}
                                    },
                                  ),
                                ),
                              )),
                          const Divider(),
                        ],
                        if (cooks.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 4),
                            child: Text('👨‍🍳 कुक स्टाफ़ (Cooks):', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.teal)),
                          ),
                          ...cooks.map((c) => Card(
                                margin: const EdgeInsets.only(bottom: 6),
                                child: ListTile(
                                  leading: const CircleAvatar(backgroundColor: Colors.teal, child: Icon(Icons.restaurant, color: Colors.white, size: 18)),
                                  title: Text('${c['name']} (${c['staff_id']})', style: const TextStyle(fontWeight: FontWeight.bold)),
                                  subtitle: const Text('लॉगिन पिन: •••• (सुरक्षा हेतु छिपाया गया)'),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.delete_outline, color: Colors.red),
                                    onPressed: () async {
                                      try {
                                        await Supabase.instance.client
                                            .from('hotel_staff')
                                            .delete()
                                            .eq('store_code', widget.storeCode)
                                            .eq('staff_id', c['staff_id']);

                                        await StaffPinVault.instance.deleteStaffPin(widget.storeCode, c['staff_id'].toString());
                                        setState(() {
                                          _staffCache.removeWhere((s) => s['staff_id'] == c['staff_id']);
                                        });

                                        final prefs = await SharedPreferences.getInstance();
                                        await StaffPinVault.instance.persistStaffCache(prefs, widget.storeCode, _staffCache);
                                        setDState(() {});
                                      } catch (_) {}
                                    },
                                  ),
                                ),
                              )),
                        ],
                      ],
                    ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('बंद करें')),
            ],
          );
        },
      ),
    );
  }

  void _startUdpBeacon() async {
    try {
      _udpBeaconSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _udpBeaconSocket?.broadcastEnabled = true;

      _udpBeaconTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        if (localIp != 'IP ढूँढ रहा है...') {
          final beacon = jsonEncode({
            'app': 'AALA_POS',
            'store_code': widget.storeCode,
            'hotel_name': widget.hotelName,
            'master_ip': localIp,
            'port': tcpServerPort,
          });
          _udpBeaconSocket?.send(utf8.encode(beacon), InternetAddress('255.255.255.255'), udpDiscoveryPort);
        }
      });
    } catch (_) {}
  }

  Future<void> _loadStaffCache() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('saved_staff_cache_${widget.storeCode}');
    if (saved != null) {
      final cachedRows = List<Map<String, dynamic>>.from(jsonDecode(saved))
          .where((staff) => staff['is_active'] != false)
          .toList();
      _staffCache = await StaffPinVault.instance.hydrateStaffPins(
        cachedRows,
        fallbackStoreCode: widget.storeCode,
      );
    }
    try {
      final res = await Supabase.instance.client
          .from('hotel_staff')
          .select()
          .eq('store_code', widget.storeCode)
          .timeout(const Duration(seconds: 5));
      final cloudRows = List<Map<String, dynamic>>.from(res)
          .where((staff) => staff['is_active'] != false)
          .toList();
      _staffCache = await StaffPinVault.instance.hydrateStaffPins(
        cloudRows,
        fallbackStoreCode: widget.storeCode,
      );
      await StaffPinVault.instance.persistStaffCache(prefs, widget.storeCode, _staffCache);
    } catch (error) {
      debugPrint('Staff cache cloud refresh failed; using saved staff: $error');
    }
  }

  void _loadRestoProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final savedName = prefs.getString('saved_hotel_name') ?? widget.hotelName;
    final savedAddr = prefs.getString('saved_hotel_address') ?? '';
    final savedPhone = prefs.getString('saved_hotel_phone') ?? '';
    final savedUpi = prefs.getString('saved_hotel_upi') ?? '';
    final savedReview = prefs.getString('saved_hotel_review') ?? '';
    final savedFooter = prefs.getString('saved_hotel_footer') ?? '';

    if (mounted) {
      setState(() {
        _restoProfile = RestaurantProfileModel.fromMap({
          'store_code': widget.storeCode,
          'name': savedName,
          'phone': savedPhone,
          'address': savedAddr,
          'upi_id': savedUpi,
          'google_review_link': savedReview,
          'footer_message': savedFooter,
        });
      });
    }

    try {
      final res = await Supabase.instance.client
          .from('restaurants')
          .select('*')
          .eq('store_code', widget.storeCode)
          .maybeSingle();

      if (res != null && mounted) {
        final profile = RestaurantProfileModel.fromMap(res);
        setState(() => _restoProfile = profile);
      }
    } catch (_) {}
  }

  void _checkPrinterStatus() async {
    try {
      final bool status = await PrintBluetoothThermal.connectionStatus;
      if (mounted) setState(() => _isPrinterConnected = status);
    } catch (_) {}
  }

  void _openPrinterDialog() async {
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: const Row(
            children: [
              Icon(Icons.print, color: Colors.blueAccent),
              SizedBox(width: 8),
              Text('ब्लूटूथ प्रिंटर सेटअप', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: FutureBuilder<List<BluetoothInfo>>(
            future: PrintBluetoothThermal.pairedBluetooths,
            builder: (c, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const SizedBox(height: 100, child: Center(child: CircularProgressIndicator()));
              }
              final list = snap.data ?? [];
              if (list.isEmpty) {
                return const Text('कोई पेयर्ड ब्लूटूथ प्रिंटर नहीं मिला। कृपया पहले फ़ोन सेटिंग्स में प्रिंटर पेयर करें।');
              }
              return SizedBox(
                width: double.maxFinite,
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: list.length,
                  itemBuilder: (context, idx) {
                    final d = list[idx];
                    return ListTile(
                      leading: const Icon(Icons.print_outlined),
                      title: Text(d.name),
                      subtitle: Text(d.macAdress),
                      onTap: () async {
                        final bool connected = await PrintBluetoothThermal.connect(macPrinterAddress: d.macAdress);
                        setState(() => _isPrinterConnected = connected);
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(connected ? 'प्रिंटर कनेक्ट हो गया!' : 'कनेक्शन विफल!'),
                            backgroundColor: connected ? Colors.green : Colors.red,
                          ),
                        );
                      },
                    );
                  },
                ),
              );
            },
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('बंद करें')),
          ],
        ),
      ),
    );
  }

  void _fetchDailyBalances() async {
    try {
      final todayStart = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day).toIso8601String();
      final res = await Supabase.instance.client
          .from('daily_expenses')
          .select()
          .or('restaurant_id.eq.${widget.storeCode},store_code.eq.${widget.storeCode}')
          .gte('created_at', todayStart);

      if (mounted) {
        double cash = 0.0;
        double bank = 0.0;
        double exp = 0.0;

        for (var row in res) {
          final amt = (row['amount'] as num?)?.toDouble() ?? 0.0;
          final title = (row['title'] ?? '').toString();
          final type = (row['type'] ?? '').toString().toUpperCase();

          if (type == 'CASH_IN' || type.contains('SALE') || type.contains('INCOME')) {
            if (title.contains('(UPI)') || title.contains('बैंक')) {
              bank += amt;
            } else {
              cash += amt;
            }
          } else {
            exp += amt;
          }
        }

        setState(() {
          todayCashTotal = cash;
          todayBankTotal = bank;
          todayExpensesTotal = exp;
        });
      }
    } catch (_) {}
  }

  void _startLocalSocketServer() async {
    try {
      final interfaces = await NetworkInterface.list()
          .timeout(const Duration(milliseconds: 1500), onTimeout: () => []);

      for (var interface in interfaces) {
        for (var addr in interface.addresses) {
          if (addr.type == InternetAddressType.IPv4 && !addr.isLoopback) {
            if (mounted) setState(() => localIp = addr.address);
            break;
          }
        }
      }

      server = await ServerSocket.bind(InternetAddress.anyIPv4, tcpServerPort);
      server!.listen((Socket client) {
        final remoteAddress = client.remoteAddress.address;
        if (_lanAuthRateLimiter.isBlocked(remoteAddress)) {
          client.write(jsonEncode({
                'type': 'AUTH_RESULT',
                'success': false,
                'error': 'RATE_LIMITED',
              }) +
              "\n");
          unawaited(client.close());
          return;
        }

        var clientAuthenticated = false;
        String? authenticatedRole;
        String? authenticatedStaffId;
        Map<String, dynamic>? pendingStaff;
        String? pendingNonce;
        final handshakeGuard = LanAuthHandshakeGuard(
          timeout: const Duration(seconds: 5),
          onTimeout: () {
            if (!clientAuthenticated) {
              _lanAuthRateLimiter.recordFailure(remoteAddress);
              unawaited(client.close());
            }
          },
        );

        decodeJsonLines(client).listen((msg) {
          try {
            if (!clientAuthenticated) {
              if (pendingStaff == null) {
                if (msg['type'] != 'AUTH_HELLO') {
                  _lanAuthRateLimiter.recordFailure(remoteAddress);
                  client.write(jsonEncode({
                        'type': 'AUTH_RESULT',
                        'success': false,
                        'error': 'AUTH_REQUIRED',
                      }) +
                      "\n");
                  unawaited(client.close());
                  return;
                }

                pendingStaff = LanClientAuthorization.findStaff(
                  expectedStoreCode: widget.storeCode,
                  requestedStoreCode: msg['store_code']?.toString() ?? '',
                  role: msg['role']?.toString() ?? '',
                  staffId: msg['staff_id']?.toString() ?? '',
                  staffCache: _staffCache,
                );

                if (pendingStaff == null) {
                  _lanAuthRateLimiter.recordFailure(remoteAddress);
                  client.write(jsonEncode({
                        'type': 'AUTH_RESULT',
                        'success': false,
                        'error': 'INVALID_STAFF',
                      }) +
                      "\n");
                  unawaited(client.close());
                  return;
                }

                pendingNonce = LanClientAuthorization.createNonce();
                client.write(jsonEncode({
                      'type': 'AUTH_CHALLENGE',
                      'nonce': pendingNonce,
                    }) +
                    "\n");
                unawaited(client.flush());
                return;
              }

              if (msg['type'] != 'AUTH_PROOF' || pendingNonce == null) {
                _lanAuthRateLimiter.recordFailure(remoteAddress);
                client.write(jsonEncode({
                      'type': 'AUTH_RESULT',
                      'success': false,
                      'error': 'INVALID_AUTH_SEQUENCE',
                    }) +
                    "\n");
                unawaited(client.close());
                return;
              }

              final pendingPin = pendingStaff?['pin']?.toString() ?? '';
              final proofValid = LanClientAuthorization.verifyProof(
                pin: pendingPin,
                nonce: pendingNonce!,
                proof: msg['proof']?.toString() ?? '',
              );
              if (!proofValid) {
                _lanAuthRateLimiter.recordFailure(remoteAddress);
                client.write(jsonEncode({
                      'type': 'AUTH_RESULT',
                      'success': false,
                      'error': 'INVALID_PROOF',
                    }) +
                    "\n");
                unawaited(client.close());
                return;
              }

              _lanAuthRateLimiter.clear(remoteAddress);
              clientAuthenticated = true;
              handshakeGuard.cancel();
              authenticatedRole = pendingStaff?['role']?.toString() ?? '';
              authenticatedStaffId =
                  pendingStaff?['staff_id']?.toString() ?? '';
              connectedClients.add(client);

              client.write(jsonEncode({
                    'type': 'AUTH_RESULT',
                    'success': true,
                    'hotel_name': widget.hotelName,
                    'tables': widget.tables,
                  }) +
                  "\n");

              if (authenticatedRole == 'waiter') {
                client.write(jsonEncode({
                      'type': 'INCENTIVE_UPDATE',
                      'active': _isIncentiveActive,
                      'pct': _incentivePct,
                    }) +
                    "\n");
              }
              pendingStaff = null;
              pendingNonce = null;
              return;
            }

            final role = authenticatedRole ?? '';
            final staffId = authenticatedStaffId ?? '';
            if (!LanClientAuthorization.canHandleMessage(
              role: role,
              staffId: staffId,
              message: msg,
            )) {
              client.write(jsonEncode({
                    'type': 'ERROR',
                    'code': 'NOT_AUTHORIZED',
                  }) +
                  "\n");
              unawaited(client.close());
              return;
            }

            if (msg['type'] == 'GET_MENU') {
              client.write(jsonEncode({
                    'type': 'MENU_DATA',
                    'menu': hotelMenu,
                  }) +
                  "\n");
              client.write(jsonEncode({
                    'type': 'INCENTIVE_UPDATE',
                    'active': _isIncentiveActive,
                    'pct': _incentivePct,
                  }) +
                  "\n");
            } else if (msg['type'] == 'NEW_KOT') {
              final int tbl = msg['table'];
              final kotId = (msg['id']?.toString().isNotEmpty ?? false)
                  ? msg['id'].toString()
                  : OfflineDatabase.instance.createId();
              final createdAt =
                  msg['created_at']?.toString() ??
                      DateTime.now().toIso8601String();
              msg['id'] = kotId;
              msg['created_at'] = createdAt;
              unawaited(OfflineDatabase.instance.enqueue(
                id: kotId,
                storeCode: widget.storeCode,
                entity: 'hotel_kots',
                payload: {
                  'id': kotId,
                  'store_code': widget.storeCode,
                  'table_no': tbl,
                  'waiter_id': staffId,
                  'items': jsonEncode(msg['items'] ?? []),
                  'status': 'pending',
                  'source': 'LAN_LOCAL',
                  'created_at': createdAt,
                },
              ));
              tableWaiterMap[tbl] = staffId;
              setState(() {
                if (tbl >= 900) {
                  parcelOrders.putIfAbsent(tbl, () => []);
                  parcelOrders[tbl]!.addAll(
                    List<Map<String, dynamic>>.from(msg['items']),
                  );
                } else {
                  activeOrders.putIfAbsent(tbl, () => []);
                  activeOrders[tbl]!.addAll(
                    List<Map<String, dynamic>>.from(msg['items']),
                  );
                  tableStateMap[tbl] = 'running';
                }
              });
              _broadcastLocal(msg);
            } else if (msg['type'] == 'BILL_READY') {
              final int tbl = msg['table'];
              setState(() => tableStateMap[tbl] = 'bill_ready');
              if (!_spokenBillTables.contains(tbl)) {
                _spokenBillTables.add(tbl);
                VoiceService.speak("टेबल $tbl का बिल तैयार है");
              }
            } else if (msg['type'] == 'ORDER_READY') {
              final int tbl = msg['table'];
              if (tbl < 900) {
                setState(() => tableStateMap[tbl] = 'ready');
              }
              _broadcastLocal(msg);
              VoiceService.speak("टेबल $tbl का खाना तैयार है");
            } else if (msg['type'] == 'RATION_DEMAND') {
              _syncMasterData();
              VoiceService.speak("रसोई से नई राशन मांग आई है");
            }
          } catch (_) {}
        },
            onDone: () {
              handshakeGuard.cancel();
              connectedClients.remove(client);
            },
            onError: (_) {
              handshakeGuard.cancel();
              connectedClients.remove(client);
            });
      });
    } catch (_) {}
  }

  void _broadcastLocal(dynamic data) {
    for (var c in List<Socket>.from(connectedClients)) {
      try {
        c.write(jsonEncode(data) + "\n");
      } catch (_) {
        connectedClients.remove(c);
      }
    }
  }

  void _shiftTable(int fromTable) {
    List<int> emptyTables = [];
    for (int i = 1; i <= widget.tables; i++) {
      if (!activeOrders.containsKey(i) || activeOrders[i]!.isEmpty) {
        emptyTables.add(i);
      }
    }

    if (emptyTables.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('⚠️ कोई भी अन्य टेबल खाली नहीं है!'), backgroundColor: Colors.orange),
      );
      return;
    }

    int targetTable = emptyTables.first;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Row(
            children: [
              const Icon(Icons.swap_horiz, color: Colors.blue),
              const SizedBox(width: 8),
              Text('टेबल T-$fromTable को शिफ्ट करें',
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('T-$fromTable का पूरा बिल किस खाली टेबल पर ट्रांसफर करना है?', style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 14),
              DropdownButtonFormField<int>(
                value: targetTable,
                decoration: const InputDecoration(
                  labelText: 'नई खाली टेबल चुनें',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.table_restaurant),
                ),
                items: emptyTables
                    .map((t) => DropdownMenuItem(value: t, child: Text('T-$t (खाली)')))
                    .toList(),
                onChanged: (val) {
                  if (val != null) setDState(() => targetTable = val);
                },
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0F172A)),
              onPressed: () async {
                Navigator.pop(ctx);
                Navigator.pop(context);

                final itemsToMove = List<Map<String, dynamic>>.from(activeOrders[fromTable] ?? []);

                setState(() {
                  activeOrders[targetTable] = itemsToMove;
                  tableStateMap[targetTable] = tableStateMap[fromTable] ?? 'running';
                  if (tableWaiterMap.containsKey(fromTable)) {
                    tableWaiterMap[targetTable] = tableWaiterMap[fromTable]!;
                    tableWaiterMap.remove(fromTable);
                  }
                  activeOrders.remove(fromTable);
                  tableStateMap.remove(fromTable);
                  _spokenBillTables.remove(fromTable);
                });

                _broadcastLocal({
                  'type': 'TABLE_SHIFT',
                  'from_table': fromTable,
                  'to_table': targetTable,
                  'items': itemsToMove,
                });

                try {
                  await Supabase.instance.client
                      .from('hotel_kots')
                      .update({
                        'table_no': targetTable,
                        'table_name': 'T-$targetTable'
                      })
                      .eq('store_code', widget.storeCode)
                      .eq('table_no', fromTable)
                      .neq('status', 'settled');
                } catch (_) {}

                VoiceService.speak("टेबल $fromTable का ऑर्डर टेबल $targetTable पर शिफ्ट किया गया");
              },
              child: const Text('शिफ्ट करें', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  void _openCounterTakeOrderSheet(int tbl) {
    final Map<dynamic, int> cart = {};

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setBState) {
          return Container(
            height: MediaQuery.of(context).size.height * 0.90,
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('🍽️ टेबल T-$tbl पर नया ऑर्डर लें',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.blueAccent)),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ],
                ),
                const Divider(),
                Expanded(
                  child: WaiterMenuOrderView(
                    menuList: hotelMenu.map((item) => MenuItemModel.fromMap(item)).toList(),
                    cart: cart,
                    onAddItem: (item) {
                      setBState(() => cart[item.id] = (cart[item.id] ?? 0) + 1);
                    },
                    onRemoveItem: (item) {
                      setBState(() {
                        if (cart.containsKey(item.id)) {
                          if (cart[item.id]! > 1) {
                            cart[item.id] = cart[item.id]! - 1;
                          } else {
                            cart.remove(item.id);
                          }
                        }
                      });
                    },
                  ),
                ),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0F172A)),
                    onPressed: cart.isEmpty
                        ? null
                        : () async {
                            List<Map<String, dynamic>> newOrderItems = [];
                            cart.forEach((id, qty) {
                              if (qty > 0) {
                                final itemMap = hotelMenu.firstWhere((item) => item['id'].toString() == id.toString(), orElse: () => {'id': id, 'name': 'Item', 'price': 0, 'cat': 'अन्य'});
                                final it = MenuItemModel.fromMap(itemMap);
                                newOrderItems.add({'name': it.name, 'price': it.price, 'qty': qty});
                              }
                            });

                            setState(() {
                              activeOrders[tbl] = newOrderItems;
                              tableStateMap[tbl] = 'running';
                              tableWaiterMap[tbl] = 'COUNTER';
                            });

                            try {
                              final createdKot = await Supabase.instance.client.from('hotel_kots').insert({
                                'store_code': widget.storeCode,
                                'table_no': tbl,
                                'waiter_id': 'COUNTER',
                                'items': jsonEncode(newOrderItems),
                                'status': 'pending',
                                'source': 'COUNTER',
                                'created_at': DateTime.now().toIso8601String(),
                              }).select('id, created_at').single();

                              _broadcastLocal({
                                'type': 'NEW_KOT',
                                'table': tbl,
                                'waiter_id': 'COUNTER',
                                'items': newOrderItems,
                                'id': createdKot['id'],
                                'created_at': createdKot['created_at'],
                              });
                            } catch (error) {
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('KOT सेव नहीं हुआ: $error')),
                                );
                              }
                              return;
                            }

                            if (mounted) Navigator.pop(context);
                            VoiceService.speak("टेबल $tbl का KOT किचन भेज दिया गया");
                          },
                    child: const Text('किचन KOT भेजें ➔',
                        style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                )
              ],
            ),
          );
        },
      ),
    );
  }

  void _settleBill(int tbl) {
    bool isParcel = tbl >= 900;
    List<Map<String, dynamic>> items = isParcel
        ? (parcelOrders[tbl] ?? [])
        : (activeOrders[tbl] ?? []);
    double subTotal = items.fold(0, (sum, it) => sum + (it['price'] * it['qty']));
    final pctCtrl = TextEditingController(text: '0');
    final customerNameCtrl = TextEditingController();
    final customerPhoneCtrl = TextEditingController();
    bool isSubmitting = false;
    // Keep an idempotency key for the exact bill payload while this dialog is open.
    String? pendingBillFingerprint;
    String? pendingBillNo;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDState) {
          double enteredPct = double.tryParse(pctCtrl.text.trim()) ?? 0.0;
          if (enteredPct < 0) enteredPct = 0;
          if (enteredPct > 99) enteredPct = 99;

          final double discountAmt = (subTotal * enteredPct) / 100;
          final double finalPayable = (subTotal - discountAmt) < 0 ? 0.0 : (subTotal - discountAmt);

          void completeSettlement(String mode) async {
            if (isSubmitting) return;
            if (items.isEmpty) {
              ScaffoldMessenger.of(this.context).showSnackBar(
                const SnackBar(content: Text('खाली ऑर्डर का बिल नहीं बनाया जा सकता।')),
              );
              return;
            }
            setDState(() => isSubmitting = true);

            final String currentWaiterId = tableWaiterMap[tbl] ?? 'SELF_COUNTER';

            final String source = isParcel ? 'PARCEL P-${tbl - 900}' : 'Table T-$tbl';
            final String customerName = customerNameCtrl.text.trim();
            final String customerPhone = customerPhoneCtrl.text.trim();
            final String phoneDigits = customerPhone.replaceAll(RegExp(r'[^0-9]'), '');
            if (phoneDigits.isNotEmpty && !(phoneDigits.length == 10 || (phoneDigits.length == 12 && phoneDigits.startsWith('91')))) {
              setDState(() => isSubmitting = false);
              ScaffoldMessenger.of(this.context).showSnackBar(const SnackBar(content: Text('ग्राहक का मोबाइल नंबर 10 अंकों का दर्ज करें।')));
              return;
            }
            final List<Map<String, dynamic>> itemsToInsert = items.map((it) {
              final double price = (it['price'] as num?)?.toDouble() ?? 0.0;
              final int quantity = (it['qty'] as num?)?.toInt() ?? 1;
              return {
                if (it['id'] != null) 'item_id': it['id'].toString(),
                'item_name': it['name'] ?? '',
                'category': it['category'] ?? it['cat'] ?? 'General',
                'price': price,
                'qty': quantity,
                'total_price': price * quantity,
              };
            }).toList();

            final billFingerprint = jsonEncode({
              'store_code': widget.storeCode,
              'table_no': tbl,
              'waiter_id': isParcel ? 'PARCEL' : currentWaiterId,
              'cashier_partner_id': _currentPartnerId,
              'cashier_partner_name': _currentPartnerName,
              'payment_mode': mode,
              'discount_pct': enteredPct,
              'discount_amt': discountAmt,
              'customer_name': customerName,
              'customer_phone': customerPhone,
              'items': itemsToInsert,
            });
            if (pendingBillFingerprint != billFingerprint || pendingBillNo == null) {
              pendingBillFingerprint = billFingerprint;
              pendingBillNo = 'BILL-${DateTime.now().microsecondsSinceEpoch}';
            }
            final String generatedBillNo = pendingBillNo!;

            try {
              final result = await Supabase.instance.client.rpc(
                'settle_hotel_order',
                params: {
                  'p_invoice': {
                    'store_code': widget.storeCode,
                    'bill_no': generatedBillNo,
                    'table_no': tbl,
                    'waiter_id': isParcel ? 'PARCEL' : currentWaiterId,
                    'cashier_partner_id': _currentPartnerId,
                    'cashier_partner_name': _currentPartnerName,
                    'subtotal': subTotal,
                    'discount_pct': enteredPct,
                    'discount_amt': discountAmt,
                    'final_amount': finalPayable,
                    'payment_mode': mode,
                    'customer_name': customerName,
                    'customer_phone': customerPhone,
                    'created_at': DateTime.now().toIso8601String(),
                  },
                  'p_items': itemsToInsert,
                  'p_source': source,
                  'p_partner_name': _currentPartnerName,
                  'p_partner_id': _currentPartnerId,
                },
              );

              if (result == null || result['invoice_id'] == null) {
                throw StateError('सर्वर ने बिल की पुष्टि नहीं की।');
              }

              if (mounted) Navigator.pop(ctx);

            } catch (error) {
              if (mounted) {
                ScaffoldMessenger.of(this.context).showSnackBar(
                  SnackBar(content: Text('बिल पूरा सेव नहीं हुआ; ऑर्डर सुरक्षित रखा गया। दोबारा जाँचें: $error')),
                );
              }
              if (ctx.mounted) setDState(() => isSubmitting = false);
              return;
            }

            if (isParcel) {
              setState(() => parcelOrders.remove(tbl));
            } else {
              _spokenBillTables.remove(tbl);
              setState(() {
                activeOrders.remove(tbl);
                tableStateMap.remove(tbl);
                tableWaiterMap.remove(tbl);
              });
            }

            _fetchDailyBalances();
            VoiceService.speak("बिल ₹${finalPayable.toInt()} $mode से प्राप्त हुआ");

            // Hindi PDF में वास्तविक UPI राशि और Google Review QR शामिल करें।
            try {
              final profile = _restoProfile;
              var receiptImage;
              final receipt = await buildThermalReceiptPdf(
                hotelName: profile?.name ?? widget.hotelName,
                address: profile?.address,
                phone: profile?.phone,
                fssai: profile?.fssaiNumber,
                gstin: profile?.gstNumber,
                tbl: tbl,
                billNo: generatedBillNo,
                paymentMode: mode,
                cashierName: _currentPartnerName,
                customerName: customerName,
                customerPhone: customerPhone,
                footerMessage: profile?.footerMessage,
                items: items,
                subTotal: subTotal,
                discount: discountAmt,
                discountPct: enteredPct,
                upiId: profile?.upiId,
                reviewUrl: profile?.googleReviewLink,
                paperWidthMm: 58,
                onImageGenerated: (imageBytes) async {
                  // Generate once; printing is performed only when explicitly selected.
                  receiptImage = imageBytes;
                },
              );
              final directory = await getTemporaryDirectory();
              final pdfFile = File('${directory.path}/$generatedBillNo.pdf');
              await pdfFile.writeAsBytes(await receipt.save(), flush: true);

              if (mounted) {
                final action = await showDialog<String>(
                  context: this.context,
                  builder: (dialogContext) => AlertDialog(
                    title: const Text('फाइनल बिल तैयार है'),
                    content: Text(
                      'बिल नंबर: $generatedBillNo\n'
                      'कुल राशि: ₹${finalPayable.toStringAsFixed(2)}\n'
                      '${phoneDigits.isEmpty ? 'ग्राहक का WhatsApp नंबर दर्ज नहीं है।' : 'ग्राहक का WhatsApp नंबर: $phoneDigits'}',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, 'later'),
                        child: const Text('बाद में'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => Navigator.pop(dialogContext, 'print'),
                        icon: const Icon(Icons.print),
                        label: const Text('केवल बिल प्रिंट'),
                      ),
                      OutlinedButton.icon(
                        onPressed: phoneDigits.isEmpty
                            ? null
                            : () => Navigator.pop(dialogContext, 'print_whatsapp'),
                        icon: const Icon(Icons.print),
                        label: const Text('प्रिंट + WhatsApp'),
                      ),
                      ElevatedButton.icon(
                        onPressed: phoneDigits.isEmpty
                            ? null
                            : () => Navigator.pop(dialogContext, 'whatsapp'),
                        icon: const Icon(Icons.chat, color: Colors.white),
                        label: const Text('केवल WhatsApp PDF'),
                      ),
                    ],
                  ),
                );

                if (action == 'print' || action == 'print_whatsapp') {
                  final imageBytes = receiptImage;
                  final printed = imageBytes != null &&
                      await UsbThermalPrinterManager.instance
                          .printPngImage(imageBytes, paperWidthMm: 58);
                  if (!printed && mounted) {
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      const SnackBar(
                        content: Text('प्रिंटर कनेक्ट नहीं है या प्रिंट विफल हुआ। PDF सुरक्षित है।'),
                      ),
                    );
                  }
                }

                if (action == 'whatsapp' || action == 'print_whatsapp') {
                  final billMessage =
                      '${profile?.name ?? widget.hotelName} का बिल $generatedBillNo, कुल ₹${finalPayable.toStringAsFixed(2)}';
                  final sharedToWhatsApp =
                      await WhatsAppBillShareService.sharePdf(
                    phone: customerPhone,
                    filePath: pdfFile.path,
                    subject: 'बिल $generatedBillNo',
                    message: billMessage,
                  );
                  if (!sharedToWhatsApp && mounted) {
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'WhatsApp पर सीधा शेयर उपलब्ध नहीं हुआ; शेयर मेन्यू खुला है। WhatsApp चुनकर ग्राहक की पुष्टि करें।',
                        ),
                      ),
                    );
                  }
                }
              }
            } catch (error) {
              if (mounted) {
                ScaffoldMessenger.of(this.context).showSnackBar(
                  SnackBar(content: Text('बिल सेव हो गया, लेकिन PDF/शेयर तैयार नहीं हुआ: $error')),
                );
              }
            }
          }

          Future<void> confirmSettlement(String mode) async {
            final confirmed = await showDialog<bool>(
              context: ctx,
              builder: (confirmContext) => AlertDialog(
                title: const Text('भुगतान की पुष्टि करें'),
                content: Text(
                  'क्या ₹${finalPayable.toStringAsFixed(2)} का भुगतान ${mode == 'CASH' ? 'नकद' : 'UPI'} से प्राप्त हो गया है?\n\nपुष्टि करने पर बिल सुरक्षित होगा और यह टेबल/पार्सल बंद हो जाएगा।',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(confirmContext, false),
                    child: const Text('वापस जाएँ'),
                  ),
                  ElevatedButton(
                    onPressed: () => Navigator.pop(confirmContext, true),
                    child: const Text('हाँ, बिल कन्फर्म करें'),
                  ),
                ],
              ),
            );
            if (confirmed == true && ctx.mounted) completeSettlement(mode);
          }

          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            title: Text(isParcel ? '📦 पार्सल बिल (P-${tbl - 900})' : 'टेबल T-$tbl का बिल',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ...items.map((it) => Text('• ${it['name']} x ${it['qty']} = ₹${(it['price'] * it['qty']).toInt()}')),
                  const Divider(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('उप-योग (Subtotal):', style: TextStyle(fontSize: 13, color: Colors.grey)),
                      Text('₹${subTotal.toStringAsFixed(2)}', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: customerNameCtrl,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'ग्राहक का नाम (वैकल्पिक)',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: customerPhoneCtrl,
                    keyboardType: TextInputType.phone,
                    maxLength: 12,
                    decoration: const InputDecoration(
                      labelText: 'ग्राहक मोबाइल नंबर (WhatsApp)',
                      counterText: '',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.phone_android),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: pctCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setDState(() {}),
                    decoration: InputDecoration(
                      labelText: 'छूट प्रतिशत (1% - 99%)',
                      suffixText: '% OFF',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                      prefixIcon: const Icon(Icons.percent, color: Colors.deepOrange),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('कुल देय राशि:', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      Text('₹${finalPayable.toStringAsFixed(2)}',
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.green)),
                    ],
                  ),
                  const Divider(),
                  if (!isParcel)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            icon: const Icon(Icons.swap_horiz, size: 16),
                            label: const Text('शिफ्ट करें', style: TextStyle(fontSize: 12)),
                            onPressed: () => _shiftTable(tbl),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            icon: const Icon(Icons.add, size: 16),
                            label: const Text('+ डिश जोड़ें', style: TextStyle(fontSize: 12)),
                            onPressed: () {
                              Navigator.pop(ctx);
                              _openCounterTakeOrderSheet(tbl);
                            },
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द')),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
                onPressed: isSubmitting ? null : () => confirmSettlement('CASH'),
                child: Text(isSubmitting ? 'सेव हो रहा है…' : '💵 कैश मिला', style: const TextStyle(color: Colors.white)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.blue),
                onPressed: isSubmitting ? null : () => confirmSettlement('UPI'),
                child: Text(isSubmitting ? 'सेव हो रहा है…' : '📱 UPI मिला', style: const TextStyle(color: Colors.white)),
              ),
            ],
          );
        },
      ),
    ).whenComplete(() {
      pctCtrl.dispose();
      customerNameCtrl.dispose();
      customerPhoneCtrl.dispose();
    });
  }

  void _openParcelOrderSheet() {
    final int parcelId = 900 + _parcelSeq;
    _parcelSeq++;

    final Map<dynamic, int> cart = {};

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setBState) {
          return Container(
            height: MediaQuery.of(context).size.height * 0.90,
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('📦 नया पार्सल ऑर्डर (P-${parcelId - 900})',
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.deepOrange)),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ],
                ),
                const Divider(),
                Expanded(
                  child: WaiterMenuOrderView(
                    menuList: hotelMenu.map((item) => MenuItemModel.fromMap(item)).toList(),
                    onAddItem: (item) {
                      setBState(() => cart[item.id] = (cart[item.id] ?? 0) + 1);
                    },
                  ),
                ),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrange),
                    onPressed: cart.isEmpty
                        ? null
                        : () async {
                            List<Map<String, dynamic>> newOrderItems = [];
                            cart.forEach((id, qty) {
                              if (qty > 0) {
                                final itemMap = hotelMenu.firstWhere((item) => item['id'].toString() == id.toString(), orElse: () => {'id': id, 'name': 'Item', 'price': 0, 'cat': 'अन्य'});
                                final it = MenuItemModel.fromMap(itemMap);
                                newOrderItems.add({'name': it.name, 'price': it.price, 'qty': qty});
                              }
                            });

                            try {
                              final createdKot = await Supabase.instance.client.from('hotel_kots').insert({
                                'store_code': widget.storeCode,
                                'table_no': parcelId,
                                'waiter_id': 'COUNTER',
                                'items': jsonEncode(newOrderItems),
                                'status': 'pending',
                                'source': 'PARCEL',
                                'created_at': DateTime.now().toIso8601String(),
                              }).select('id, created_at').single();

                              _broadcastLocal({
                                'type': 'NEW_KOT',
                                'table': parcelId,
                                'waiter_id': 'COUNTER',
                                'items': newOrderItems,
                                'id': createdKot['id'],
                                'created_at': createdKot['created_at'],
                              });
                            } catch (error) {
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('पार्सल KOT सेव नहीं हुआ: $error')),
                                );
                              }
                              return;
                            }

                            setState(() => parcelOrders[parcelId] = newOrderItems);
                            if (mounted) Navigator.pop(context);
                          },
                    child: const Text('पार्सल KOT भेजें ➔',
                        style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                )
              ],
            ),
          );
        },
      ),
    );
  }

  void _openDishEditDialog([Map<String, dynamic>? dish]) {
    final nameCtrl = TextEditingController(text: dish?['name'] ?? '');
    final priceCtrl = TextEditingController(text: dish != null ? dish['price'].toString() : '');
    final catCtrl = TextEditingController(text: dish?['cat'] ?? 'सब्जी');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(dish == null ? 'नई डिश जोड़ें' : 'डिश विवरण बदलें'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'डिश का नाम')),
            TextField(controller: priceCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'कीमत (₹)')),
            TextField(controller: catCtrl, decoration: const InputDecoration(labelText: 'श्रेणी (Category)')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द')),
          ElevatedButton(
            onPressed: () {
              final name = nameCtrl.text.trim();
              final price = double.tryParse(priceCtrl.text.trim()) ?? 0.0;
              if (name.isEmpty || price <= 0) return;

              setState(() {
                if (dish == null) {
                  hotelMenu.add({
                    'id': DateTime.now().millisecondsSinceEpoch.toString(),
                    'name': name,
                    'price': price,
                    'cat': catCtrl.text.trim(),
                    'available': true,
                  });
                } else {
                  dish['name'] = name;
                  dish['price'] = price;
                  dish['cat'] = catCtrl.text.trim();
                }
              });
              _saveMenu();
              Navigator.pop(ctx);
            },
            child: const Text('सुरक्षित करें'),
          ),
        ],
      ),
    );
  }

  void _logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    if (mounted) {
      Navigator.pushAndRemoveUntil(
          context, MaterialPageRoute(builder: (_) => const AppGateway()), (r) => false);
    }
  }

  void _confirmAndLogout() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red),
            SizedBox(width: 8),
            Text('लॉगआउट की पुष्टि', style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
        content: const Text('क्या आप सच में इस होटल काउंटर से लॉगआउट करना चाहते हैं?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              Navigator.pop(ctx);
              _logout();
            },
            child: const Text('लॉगआउट', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  // Side Drawer - White Menu Icon & All ERP Options
  Widget _buildAppDrawer() {
    return Drawer(
      child: Column(
        children: [
          UserAccountsDrawerHeader(
            decoration: const BoxDecoration(color: Color(0xFF0F172A)),
            accountName: Text(
              widget.hotelName,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17),
            ),
            accountEmail: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('स्टोर कोड: ${widget.storeCode}  •  टेबल्स: ${widget.tables}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12)),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.green.shade900,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '👤 गल्ला प्रभारी: $_currentPartnerName',
                    style: const TextStyle(color: Colors.greenAccent, fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            currentAccountPicture: const CircleAvatar(
              backgroundColor: Colors.amber,
              child: Icon(Icons.storefront, size: 36, color: Color(0xFF0F172A)),
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.bolt, color: Colors.deepOrange),
                  title: const Text('वेटर इंसेंटिव ऑफर', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(_isIncentiveActive ? 'ऑफर चालू है (वेटर्स को 1% दिखेगा)' : 'अभी बंद है (सामान्य समय)'),
                  value: _isIncentiveActive,
                  activeColor: Colors.deepOrange,
                  onChanged: (val) => _toggleIncentiveOffer(val),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.swap_horiz, color: Colors.indigo),
                  title: const Text('गल्ला हैंडओवर (Shift Change)', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('पिन डालकर दूसरा पार्टनर गल्ला संभाले'),
                  onTap: () {
                    Navigator.pop(context);
                    _showPartnerHandoverDialog();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.badge_outlined, color: Colors.blueAccent),
                  title: const Text('स्टाफ़ ID (वेटर व कुक)', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('नया स्टाफ़ जोड़ें या पिन बदलें'),
                  onTap: () {
                    Navigator.pop(context);
                    _openStaffManagementDialog();
                  },
                ),
                ListTile(
                  leading: Icon(Icons.print, color: _isPrinterConnected ? Colors.green : Colors.grey),
                  title: const Text('ब्लूटूथ प्रिंटर सेटअप', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text(_isPrinterConnected ? 'प्रिंटर कनेक्टेड है' : 'प्रिंटर पेयर व टेस्ट करें'),
                  onTap: () {
                    Navigator.pop(context);
                    _openPrinterDialog();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.qr_code_2, color: Colors.teal),
                  title: const Text('टेबल QR स्टैंडी जनरेटर', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('टेबल स्टैंडी PDF बनाएं व प्रिंट करें'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => QrTableGeneratorScreen(
                          storeCode: widget.storeCode,
                          hotelName: widget.hotelName,
                          totalTables: widget.tables,
                        ),
                      ),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.inventory_2_outlined, color: Colors.lightGreen),
                  title: const Text('स्मार्ट राशन व सप्लायर्स', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('मंडी, दूध, किराना खर्च व WhatsApp पर्ची'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => VendorRationScreen(storeCode: widget.storeCode)),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.emoji_events_outlined, color: Colors.amber),
                  title: const Text('स्टार वेटर रैंकिंग', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('वेटर बिक्री व 1% इंसेंटिव ट्रैकिंग'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => StarWaiterScreen(storeCode: widget.storeCode)),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.handshake_outlined, color: Colors.cyan),
                  title: const Text('पार्टनर लेज़र व लाभ बंटवारा', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('जेब खर्च, आहरण व 1-टैप सेटलमेंट'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => PartnerLedgerScreen(storeCode: widget.storeCode)),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.account_balance_wallet_outlined, color: Colors.purple),
                  title: const Text('दैनिक खर्च (Daily Expenses)', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('गल्ले की रोकड़ से हुए खर्चे जोड़ें'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => DailyExpenseScreen(
                          restaurantId: widget.storeCode,
                          totalCashSalesToday: todayCashTotal,
                        ),
                      ),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.bar_chart_rounded, color: Colors.deepOrange),
                  title: const Text('बिक्री रिपोर्ट्स (Sales Analytics)', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('तारीख-वाइज व डिश-वाइज बिक्री'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => CounterReportsScreen(storeCode: widget.storeCode, hotelName: widget.hotelName)),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.settings_outlined, color: Colors.blueGrey),
                  title: const Text('होटल सेटिंग्स', style: TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: const Text('होटल नाम, पता, UPI ID व वेंडर लिस्ट'),
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => RestaurantSettingsScreen(
                          storeCode: widget.storeCode,
                          initialProfile: _restoProfile,
                          onSave: (p) => setState(() => _restoProfile = p),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          ListTile(
            tileColor: Colors.red.shade50,
            leading: const Icon(Icons.logout, color: Colors.red),
            title: const Text('लॉगआउट करें (Exit Store)',
                style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold, fontSize: 15)),
            onTap: () {
              Navigator.pop(context);
              _confirmAndLogout();
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double netCashInRegister = todayCashTotal - todayExpensesTotal;

    return PopScope(
      canPop: false,
      child: Scaffold(
        drawer: _buildAppDrawer(),
        appBar: AppBar(
          iconTheme: const IconThemeData(color: Colors.white),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.hotelName, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
              Text(
                'गल्ला: $_currentPartnerName',
                style: const TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          backgroundColor: const Color(0xFF0F172A),
          actions: [
            TextButton.icon(
              icon: const Icon(Icons.swap_horiz, color: Colors.amberAccent, size: 18),
              label: const Text('हैंडओवर', style: TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 12)),
              onPressed: _showPartnerHandoverDialog,
            ),
            IconButton(
              icon: Icon(Icons.print, color: _isPrinterConnected ? Colors.greenAccent : Colors.white60),
              tooltip: 'प्रिंटर',
              onPressed: _openPrinterDialog,
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(26),
            child: Container(
              color: const Color(0xFF1E293B),
              child: Center(
                  child: Text('हॉटस्पॉट सर्वर IP: $localIp (ऑटो-डिस्कवरी सक्रिय)',
                      style: const TextStyle(color: Colors.yellowAccent, fontSize: 13))),
            ),
          ),
        ),

        body: _currentTab == 0
            ? _buildTablesView(netCashInRegister)
            : (_currentTab == 1 ? _buildMenuView() : _buildQuickPosView()),

        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _currentTab,
          onTap: (idx) => setState(() => _currentTab = idx),
          backgroundColor: const Color(0xFF0F172A),
          selectedItemColor: Colors.amber,
          unselectedItemColor: Colors.white60,
          type: BottomNavigationBarType.fixed,
          items: const [
            BottomNavigationBarItem(icon: Icon(Icons.table_restaurant), label: 'टेबल्स व पार्सल'),
            BottomNavigationBarItem(icon: Icon(Icons.menu_book), label: 'होटल मेन्यू'),
            BottomNavigationBarItem(icon: Icon(Icons.flash_on), label: 'क्विक बिलिंग (POS)'),
          ],
        ),
      ),
    );
  }

  Widget _buildTablesView(double netCashInRegister) {
    return Column(
      children: [
        if (pendingQrOrders.isNotEmpty)
          Container(
            color: Colors.amber.shade100,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                const Icon(Icons.notifications_active, color: Colors.deepOrange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('🔔 ${pendingQrOrders.length} नए QR टेबल ऑर्डर मंज़ूरी हेतु पेंडिंग हैं!',
                      style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.deepOrange)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrange),
                  onPressed: _openPendingQrOrdersSheet,
                  child: const Text('जाँचें ➔', style: TextStyle(color: Colors.white, fontSize: 12)),
                ),
              ],
            ),
          ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          color: const Color(0xFF0F172A),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.green.shade700, width: 1.2),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('💵 गल्ला (रोकड़)',
                          style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.bold)),
                      Text('₹${netCashInRegister.toStringAsFixed(0)}',
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E293B),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.blue.shade700, width: 1.2),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('📱 बैंक (UPI)',
                          style: TextStyle(color: Colors.lightBlueAccent, fontSize: 11, fontWeight: FontWeight.bold)),
                      Text('₹${todayBankTotal.toStringAsFixed(0)}',
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _openParcelOrderSheet,
                  icon: const Icon(Icons.takeout_dining, color: Colors.white, size: 20),
                  label: const Text("📦 पार्सल ऑर्डर", style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepOrangeAccent,
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (parcelOrders.isNotEmpty)
          Container(
            height: 52,
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: parcelOrders.entries.map((e) {
                return Padding(
                  padding: const EdgeInsets.only(right: 8.0),
                  child: ActionChip(
                    backgroundColor: Colors.deepOrange.shade100,
                    avatar: const Icon(Icons.shopping_bag, color: Colors.deepOrange, size: 18),
                    label: Text('P-${e.key - 900} (बिल करें)',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.deepOrange)),
                    onPressed: () => _settleBill(e.key),
                  ),
                );
              }).toList(),
            ),
          ),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3, crossAxisSpacing: 10, mainAxisSpacing: 10),
            itemCount: widget.tables,
            itemBuilder: (ctx, i) {
              int tbl = i + 1;
              String st = tableStateMap[tbl] ?? 'empty';
              Color c = st == 'bill_ready'
                  ? Colors.purple
                  : (st == 'ready' ? Colors.teal : (st == 'running' ? Colors.red : Colors.green));
              String label = st == 'bill_ready'
                  ? 'बिल तैयार 🔔'
                  : (st == 'ready' ? 'खाना तैयार ✓' : (st == 'running' ? 'ऑर्डर चालू' : 'खाली (टैप करें)'));

              return InkWell(
                onTap: () {
                  if (st == 'empty') {
                    _openCounterTakeOrderSheet(tbl);
                  } else {
                    _settleBill(tbl);
                  }
                },
                child: Container(
                  decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(10)),
                  child: Center(
                      child: Text('T-$tbl\n$label',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold))),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildMenuView() {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: const Color(0xFF0F172A),
        icon: const Icon(Icons.add, color: Colors.white),
        label: const Text('नई डिश जोड़ें', style: TextStyle(color: Colors.white)),
        onPressed: () => _openDishEditDialog(),
      ),
      body: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: hotelMenu.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (ctx, idx) {
          final it = hotelMenu[idx];
          final bool isAvail = it['available'] != false;

          return Card(
            child: ListTile(
              title: Text(it['name'], style: TextStyle(fontWeight: FontWeight.bold, decoration: isAvail ? null : TextDecoration.lineThrough)),
              subtitle: Text('श्रेणी: ${it['cat'] ?? 'General'}  •  भाव: ₹${it['price']}'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: isAvail,
                    activeColor: Colors.green,
                    onChanged: (val) {
                      setState(() => it['available'] = val);
                      _saveMenu();
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.edit, color: Colors.blue),
                    onPressed: () => _openDishEditDialog(it),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildQuickPosView() {
    return CounterSaleScreen(
      storeCode: widget.storeCode,
      onTableOrderAdded: (kot) {
        final tableNo = int.tryParse(kot['table']?.toString() ?? '') ?? 0;
        final items = List<Map<String, dynamic>>.from(kot['items'] as List? ?? []);
        if (tableNo > 0) {
          activeOrders.putIfAbsent(tableNo, () => []).addAll(items);
          tableWaiterMap[tableNo] = 'COUNTER';
          tableStateMap[tableNo] = 'running';
        }
        _broadcastLocal(kot);
        if (mounted) setState(() {});
      },
    );
  }
}

// =========================================================================
// 6. Full Waiter App (Dynamic Incentive Banner & Food Ready Top Alert)
// =========================================================================
class FullWaiterApp extends StatefulWidget {
  final String storeCode, staffId, staffPin;
  final int tables;
  const FullWaiterApp({
    super.key,
    required this.storeCode,
    required this.tables,
    required this.staffId,
    required this.staffPin,
  });
  @override
  State<FullWaiterApp> createState() => _FullWaiterAppState();
}

class _FullWaiterAppState extends State<FullWaiterApp> {
  String _counterIp = '192.168.43.1';
  bool _socketConnected = false;
  bool _socketConnecting = false;
  Socket? _waiterSocket;
  List<Map<String, dynamic>> menu = [];
  Map<int, List<Map<String, dynamic>>> liveTables = {};
  Map<int, String> tableStatus = {};
  List<Map<String, dynamic>> pendingQrOrders = [];
  RealtimeChannel? _qrOrderChannel;
  final Set<String> _processingQrOrderIds = {};
  final Set<String> _spokenReadyKots = {};
  Timer? _waiterSyncTimer;

  bool _incentiveActive = false;
  double _incentivePct = 1.0;
  final Set<int> _readyTablesAlert = {};

  @override
  void initState() {
    super.initState();
    _loadMenu();
    _initNetworkAndSync();
    _listenForQrOrders();

    _waiterSyncTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (!_socketConnected) {
        _connectToSocket();
        _syncFromCloud();
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) => checkForAppUpdates(context));
  }

  @override
  void dispose() {
    _waiterSyncTimer?.cancel();
    _waiterSocket?.destroy();
    if (_qrOrderChannel != null) {
      try {
        unawaited(Supabase.instance.client.removeChannel(_qrOrderChannel!));
      } catch (_) {}
    }
    super.dispose();
  }

  void _listenForQrOrders() {
    try {
      _qrOrderChannel = Supabase.instance.client
          .channel('waiter-qr-orders-${widget.storeCode}')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'qr_orders',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'store_code',
              value: widget.storeCode,
            ),
            callback: (payload) {
              final record = payload.newRecord;
              final id = record['id']?.toString();
              if (id == null || !mounted) return;
              setState(() {
                if (record['status'] == 'PENDING_APPROVAL') {
                  pendingQrOrders.removeWhere((order) => order['id'].toString() == id);
                  pendingQrOrders.insert(0, record);
                } else {
                  pendingQrOrders.removeWhere((order) => order['id'].toString() == id);
                }
              });
              if (record['status'] == 'PENDING_APPROVAL') {
                VoiceService.speak('नया ग्राहक QR ऑर्डर वेटर पुष्टि के लिए आया है');
              }
            },
          )
          .subscribe();
      _fetchPendingQrOrders();
    } catch (error) {
      debugPrint('QR order subscription failed: $error');
    }
  }

  Future<void> _fetchPendingQrOrders() async {
    try {
      final rows = await Supabase.instance.client
          .from('qr_orders')
          .select('*')
          .eq('store_code', widget.storeCode)
          .eq('status', 'PENDING_APPROVAL')
          .order('created_at', ascending: false);
      if (mounted) {
        setState(() {
          pendingQrOrders = List<Map<String, dynamic>>.from(rows);
        });
      }
    } catch (error) {
      debugPrint('Pending QR order fetch failed: $error');
    }
  }

  Future<void> _handleWaiterQrOrderAction(
    Map<String, dynamic> qrOrder,
    bool isAccepted,
  ) async {
    final orderId = qrOrder['id'].toString();
    if (!_processingQrOrderIds.add(orderId)) return;

    final tableNo = int.tryParse(qrOrder['table_no'].toString()) ?? 0;
    try {
      if (isAccepted) {
        dynamic rawItems = qrOrder['items'];
        List<Map<String, dynamic>> items = [];
        if (rawItems is List) {
          items = List<Map<String, dynamic>>.from(rawItems);
        } else if (rawItems is String) {
          items = List<Map<String, dynamic>>.from(jsonDecode(rawItems));
        }
        if (items.isEmpty) {
          throw StateError('QR ऑर्डर में कोई आइटम नहीं है');
        }

        final createdKot = await Supabase.instance.client
            .from('hotel_kots')
            .insert({
              'store_code': widget.storeCode,
              'table_no': tableNo,
              'waiter_id': widget.staffId,
              'items': jsonEncode(items),
              'status': 'pending',
              'source': 'QR_DIGITAL',
              'created_at': DateTime.now().toIso8601String(),
            })
            .select('id, created_at')
            .single();

        await Supabase.instance.client
            .from('qr_orders')
            .update({'status': 'ACCEPTED'})
            .eq('id', orderId);

        if (mounted) {
          setState(() {
            liveTables.putIfAbsent(tableNo, () => []).addAll(items);
            tableStatus[tableNo] = 'running';
            pendingQrOrders.removeWhere((order) => order['id'].toString() == orderId);
          });
        }

        final message = {
          'type': 'NEW_KOT',
          'table': tableNo,
          'waiter_id': widget.staffId,
          'items': items,
          'id': createdKot['id'],
          'created_at': createdKot['created_at'],
        };
        if (_socketConnected && _waiterSocket != null) {
          _waiterSocket!.write('${jsonEncode(message)}\n');
        }
        VoiceService.speak('टेबल $tableNo का QR ऑर्डर किचन भेज दिया गया');
      } else {
        await Supabase.instance.client
            .from('qr_orders')
            .update({'status': 'REJECTED'})
            .eq('id', orderId);
        if (mounted) {
          setState(() {
            pendingQrOrders.removeWhere((order) => order['id'].toString() == orderId);
          });
        }
        VoiceService.speak('टेबल $tableNo का QR ऑर्डर निरस्त किया गया');
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('QR ऑर्डर अपडेट नहीं हुआ: $error')),
        );
      }
    } finally {
      _processingQrOrderIds.remove(orderId);
    }
  }

  void _openWaiterQrOrdersSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.78,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'ग्राहक QR ऑर्डर — वेटर पुष्टि',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: pendingQrOrders.isEmpty
                  ? const Center(child: Text('अभी कोई QR ऑर्डर पेंडिंग नहीं है'))
                  : ListView.builder(
                      padding: const EdgeInsets.all(12),
                      itemCount: pendingQrOrders.length,
                      itemBuilder: (context, index) {
                        final order = pendingQrOrders[index];
                        final id = order['id'].toString();
                        final tableNo = order['table_no'];
                        dynamic rawItems = order['items'];
                        List items = rawItems is List ? rawItems : [];
                        if (rawItems is String) {
                          try {
                            items = jsonDecode(rawItems) as List;
                          } catch (_) {}
                        }
                        final isProcessing = _processingQrOrderIds.contains(id);
                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text('टेबल T-$tableNo', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                                    Text('₹${order['total_amount'] ?? 0}', style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.green)),
                                  ],
                                ),
                                const Divider(),
                                ...items.map((item) => Text('• ${item['name']} × ${item['qty']}')),
                                const SizedBox(height: 10),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    OutlinedButton(
                                      onPressed: isProcessing
                                          ? null
                                          : () async {
                                              await _handleWaiterQrOrderAction(order, false);
                                              if (mounted) Navigator.pop(sheetContext);
                                            },
                                      child: const Text('निरस्त'),
                                    ),
                                    const SizedBox(width: 8),
                                    ElevatedButton(
                                      onPressed: isProcessing
                                          ? null
                                          : () async {
                                              await _handleWaiterQrOrderAction(order, true);
                                              if (mounted) Navigator.pop(sheetContext);
                                            },
                                      child: Text(isProcessing ? 'प्रोसेस...' : 'कन्फर्म करके KOT भेजें'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _initNetworkAndSync() async {
    final prefs = await SharedPreferences.getInstance();
    _counterIp = prefs.getString('saved_counter_ip') ?? '192.168.43.1';
    _connectToSocket();
    _syncFromCloud();
  }

  void _connectToSocket() async {
    if (_socketConnecting || _socketConnected || widget.staffPin.trim().isEmpty) {
      return;
    }
    _socketConnecting = true;
    try {
      final socket = await Socket.connect(
        _counterIp,
        tcpServerPort,
        timeout: const Duration(seconds: 2),
      );
      _waiterSocket = socket;
      final authCompleter = Completer<bool>();

      decodeJsonLines(socket).listen(
        (msg) {
          try {
            if (msg['type'] == 'AUTH_CHALLENGE') {
              final proof = LanClientAuthorization.createProof(
                pin: widget.staffPin,
                nonce: msg['nonce']?.toString() ?? '',
              );
              socket.write(
                jsonEncode({'type': 'AUTH_PROOF', 'proof': proof}) + "\n",
              );
              unawaited(socket.flush());
            } else if (msg['type'] == 'AUTH_RESULT') {
              final success = msg['success'] == true;
              if (!authCompleter.isCompleted) {
                authCompleter.complete(success);
              }
              if (success) {
                if (mounted) setState(() => _socketConnected = true);
                socket.write(jsonEncode({'type': 'GET_MENU'}) + "\n");
                unawaited(socket.flush());
              }
            } else if (msg['type'] == 'MENU_DATA' && mounted) {
              setState(() => menu = List<Map<String, dynamic>>.from(msg['menu']));
            } else if (msg['type'] == 'INCENTIVE_UPDATE' && mounted) {
              setState(() {
                _incentiveActive = msg['active'] ?? false;
                _incentivePct = (msg['pct'] as num?)?.toDouble() ?? 1.0;
              });
            } else if (msg['type'] == 'ORDER_READY' && mounted) {
              final int tbl = msg['table'];
              setState(() => _readyTablesAlert.add(tbl));
              VoiceService.speak("टेबल $tbl का खाना तैयार है, तुरंत पिक करें");
            }
          } catch (_) {
            if (!authCompleter.isCompleted) authCompleter.complete(false);
          }
        },
        onDone: () {
          if (!authCompleter.isCompleted) authCompleter.complete(false);
          if (mounted) setState(() => _socketConnected = false);
        },
        onError: (_) {
          if (!authCompleter.isCompleted) authCompleter.complete(false);
          if (mounted) setState(() => _socketConnected = false);
        },
      );

      socket.write(
        jsonEncode({
              'type': 'AUTH_HELLO',
              'store_code': widget.storeCode,
              'role': 'waiter',
              'staff_id': widget.staffId,
            }) +
            "\n",
      );
      await socket.flush();
      final authenticated = await authCompleter.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => false,
      );
      if (!authenticated) {
        socket.destroy();
        if (identical(_waiterSocket, socket)) _waiterSocket = null;
        if (mounted) setState(() => _socketConnected = false);
      }
    } catch (_) {
      if (mounted) setState(() => _socketConnected = false);
    } finally {
      _socketConnecting = false;
    }
  }

  void _loadMenu() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('saved_menu_${widget.storeCode}');
    if (saved != null) {
      setState(() => menu = List<Map<String, dynamic>>.from(jsonDecode(saved)));
    } else {
      setState(() => menu = List.from(defaultHotelMenu));
    }
  }

  void _syncFromCloud() async {
    try {
      final kots = await Supabase.instance.client
          .from('hotel_kots')
          .select()
          .eq('store_code', widget.storeCode)
          .neq('status', 'settled');

      if (kots != null && mounted) {
        Map<int, List<Map<String, dynamic>>> tempOrders = {};
        Map<int, String> tempStatus = {};

        for (var k in kots) {
          int tbl = k['table_no'];
          String st = k['status'];
          String id = k['id'];

          dynamic rawItems = k['items'];
          List items = (rawItems is List) ? rawItems : [];
          if (rawItems is String) {
            try { items = jsonDecode(rawItems); } catch (_) {}
          }

          tempOrders.putIfAbsent(tbl, () => []);
          tempOrders[tbl]!.addAll(List<Map<String, dynamic>>.from(items));
          tempStatus[tbl] = st;

          if (st == 'ready') {
            _readyTablesAlert.add(tbl);
            if (!_spokenReadyKots.contains(id)) {
              _spokenReadyKots.add(id);
              VoiceService.speak("टेबल $tbl का ऑर्डर तैयार है");
            }
          }
        }
        setState(() {
          liveTables = tempOrders;
          tableStatus = tempStatus;
        });
      }
    } catch (_) {}
  }

  void _openOrderSheet(int tableNum) {
    final Map<dynamic, int> cart = {};
    final List<Map<String, dynamic>> existingItems = liveTables[tableNum] ?? [];
    double waiterDiscountAmt = 0.0;
    double waiterDiscountPct = 0.0;

    void askMasterPinForDiscount(StateSetter setBState, double currentTotal) {
      final pinCtrl = TextEditingController();
      showDialog(
        context: context,
        builder: (pCtx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: const Row(
            children: [
              Icon(Icons.lock, color: Colors.redAccent),
              SizedBox(width: 8),
              Text('काउंटर अनुमति आवश्यक', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('छूट हेतु काउंटर मास्टर अपना 4-अंक स्टोर पिन डालें:', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 12),
              TextField(
                controller: pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                maxLength: 4,
                decoration: const InputDecoration(
                  labelText: 'मास्टर पिन (Counter PIN)',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.password),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(pCtx), child: const Text('रद्द')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0F172A)),
              onPressed: () async {
                final enteredPin = pinCtrl.text.trim();
                final prefs = await SharedPreferences.getInstance();
                String? savedMasterPin;
                try {
                  savedMasterPin = await StaffPinVault.instance.readMasterPin(widget.storeCode);
                } catch (error) {
                  debugPrint('Secure master PIN unavailable: $error');
                }

                bool isAuthorized = (savedMasterPin != null && enteredPin == savedMasterPin);

                if (!isAuthorized) {
                  try {
                    final res = await Supabase.instance.client
                        .from('restaurants')
                        .select('master_pin, pin')
                        .eq('store_code', widget.storeCode)
                        .maybeSingle();
                    if (res != null && (res['master_pin'] == enteredPin || res['pin'] == enteredPin)) {
                      isAuthorized = true;
                      await StaffPinVault.instance.writeMasterPin(widget.storeCode, enteredPin);
                    }
                  } catch (_) {}
                }

                if (isAuthorized) {
                  Navigator.pop(pCtx);

                  final pctInputCtrl = TextEditingController();
                  showDialog(
                    context: context,
                    builder: (dCtx) => AlertDialog(
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      title: const Text('छूट प्रतिशत (%) दर्ज करें', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      content: TextField(
                        controller: pctInputCtrl,
                        keyboardType: TextInputType.number,
                        autofocus: true,
                        decoration: const InputDecoration(
                          labelText: 'प्रतिशत (1% से 99%)',
                          suffixText: '%',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('रद्द')),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrange),
                          onPressed: () {
                            double val = double.tryParse(pctInputCtrl.text.trim()) ?? 0.0;
                            if (val > 99) val = 99;
                            if (val > 0) {
                              setBState(() {
                                waiterDiscountPct = val;
                                waiterDiscountAmt = (currentTotal * val) / 100;
                              });
                              Navigator.pop(dCtx);
                            }
                          },
                          child: const Text('लागू करें', style: TextStyle(color: Colors.white)),
                        )
                      ],
                    ),
                  );
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('❌ गलत काउंटर पिन!'), backgroundColor: Colors.red),
                  );
                }
              },
              child: const Text('सत्यापित करें', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setBState) {
          final List<Map<String, dynamic>> draftItems = [];
          double draftTotal = 0.0;
          cart.forEach((id, qty) {
            if (qty > 0) {
              final itemMap = menu.firstWhere(
                  (item) => item['id'].toString() == id.toString(),
                  orElse: () => {'id': id, 'name': 'Item', 'price': 0, 'category': 'अन्य'},
                );
              final it = MenuItemModel.fromMap(itemMap);
              draftItems.add({'id': id, 'name': it.name, 'price': it.price, 'qty': qty});
              draftTotal += (it.price * qty);
            }
          });

          final double netTotal = (draftTotal - waiterDiscountAmt) < 0 ? 0 : (draftTotal - waiterDiscountAmt);

          return Container(
            height: MediaQuery.of(context).size.height * 0.92,
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('टेबल T-$tableNum ऑर्डर व री-ऑर्डर', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ],
                ),
                const Divider(),
                if (existingItems.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: Colors.orange.shade50, borderRadius: BorderRadius.circular(8)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('टेबल पर चालू खाना:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                        ...existingItems.map((e) => Text('• ${e['name']} x ${e['qty']}', style: const TextStyle(fontSize: 12))),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                Expanded(
                  child: WaiterMenuOrderView(
                    menuList: menu.map((item) => MenuItemModel.fromMap(item)).toList(),
                    cart: cart,
                    onAddItem: (item) {
                      setBState(() => cart[item.id] = (cart[item.id] ?? 0) + 1);
                    },
                    onRemoveItem: (item) {
                      setBState(() {
                        if (cart.containsKey(item.id)) {
                          if (cart[item.id]! > 1) {
                            cart[item.id] = cart[item.id]! - 1;
                          } else {
                            cart.remove(item.id);
                          }
                        }
                      });
                    },
                  ),
                ),
                const Divider(thickness: 1.2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    OutlinedButton.icon(
                      icon: const Icon(Icons.lock_outline, size: 15, color: Colors.redAccent),
                      label: Text(
                        waiterDiscountAmt > 0 ? '${waiterDiscountPct.toInt()}% छूट लागू' : 'छूट (% Off)',
                        style: const TextStyle(fontSize: 12, color: Colors.redAccent, fontWeight: FontWeight.bold),
                      ),
                      onPressed: () => askMasterPinForDiscount(setBState, draftTotal),
                    ),
                    Text('कुल: ₹${netTotal.toStringAsFixed(0)}',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.green)),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (existingItems.isNotEmpty)
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Colors.purple),
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                          onPressed: () async {
                            if (_socketConnected && _waiterSocket != null) {
                              try {
                                _waiterSocket!.write(jsonEncode({'type': 'BILL_READY', 'table': tableNum, 'staff_id': widget.staffId}) + "\n");
                              } catch (_) {}
                            }
                            try {
                              await Supabase.instance.client
                                  .from('hotel_kots')
                                  .update({'status': 'bill_ready'})
                                  .eq('store_code', widget.storeCode)
                                  .eq('table_no', tableNum);
                            } catch (_) {}
                            if (mounted) Navigator.pop(context);
                            _syncFromCloud();
                          },
                          child: const Text('बिल तैयार', style: TextStyle(color: Colors.purple, fontWeight: FontWeight.bold)),
                        ),
                      ),
                    if (existingItems.isNotEmpty) const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.orange.shade800,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        icon: const Icon(Icons.send, color: Colors.white, size: 18),
                        label: Text(
                          cart.isEmpty ? 'KOT भेजें' : 'KOT भेजें (${draftItems.length} व्यंजन)',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                        onPressed: cart.isEmpty
                            ? null
                            : () async {
                                List<Map<String, dynamic>> newOrderItems = [];
                                cart.forEach((id, qty) {
                                  if (qty > 0) {
                                    final itemMap = menu.firstWhere((item) => item['id'].toString() == id.toString(), orElse: () => {'id': id, 'name': 'Item', 'price': 0, 'category': 'अन्य'});
                                    final it = MenuItemModel.fromMap(itemMap);
                                    newOrderItems.add({'name': it.name, 'price': it.price, 'qty': qty});
                                  }
                                });

                                try {
                                  final createdKot = await Supabase.instance.client.from('hotel_kots').insert({
                                    'store_code': widget.storeCode,
                                    'table_no': tableNum,
                                    'waiter_id': widget.staffId,
                                    'items': jsonEncode(newOrderItems),
                                    'status': 'pending',
                                    'source': 'WAITER',
                                    'created_at': DateTime.now().toIso8601String(),
                                  }).select('id, created_at').single();

                                  if (_socketConnected && _waiterSocket != null) {
                                    _waiterSocket!.write(jsonEncode({
                                      'type': 'NEW_KOT',
                                      'table': tableNum,
                                      'waiter_id': widget.staffId,
                                      'items': newOrderItems,
                                      'id': createdKot['id'],
                                      'created_at': createdKot['created_at'],
                                    }) + "\n");
                                  }
                                } catch (error) {
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('KOT सेव नहीं हुआ: $error')),
                                    );
                                  }
                                  return;
                                }

                                if (mounted) Navigator.pop(context);
                                _syncFromCloud();
                              },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openWaiterParcelSheet() {
    final Map<dynamic, int> cart = {};

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setBState) {
          return Container(
            height: MediaQuery.of(context).size.height * 0.90,
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('📦 वेटर पार्सल KOT',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.deepOrange)),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                  ],
                ),
                const Divider(),
                Expanded(
                  child: WaiterMenuOrderView(
                    menuList: menu.map((item) => MenuItemModel.fromMap(item)).toList(),
                    cart: cart,
                    onAddItem: (item) {
                      setBState(() => cart[item.id] = (cart[item.id] ?? 0) + 1);
                    },
                  ),
                ),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrange),
                    onPressed: cart.isEmpty
                        ? null
                        : () async {
                            final int parcelId = 900 + (DateTime.now().millisecondsSinceEpoch % 100);
                            List<Map<String, dynamic>> newOrderItems = [];
                            cart.forEach((id, qty) {
                              if (qty > 0) {
                                final itemMap = menu.firstWhere((item) => item['id'].toString() == id.toString(), orElse: () => {'id': id, 'name': 'Item', 'price': 0, 'category': 'अन्य'});
                                final it = MenuItemModel.fromMap(itemMap);
                                newOrderItems.add({'name': it.name, 'price': it.price, 'qty': qty});
                              }
                            });

                            try {
                              final createdKot = await Supabase.instance.client.from('hotel_kots').insert({
                                'store_code': widget.storeCode,
                                'table_no': parcelId,
                                'waiter_id': widget.staffId,
                                'items': jsonEncode(newOrderItems),
                                'status': 'pending',
                                'source': 'PARCEL',
                                'created_at': DateTime.now().toIso8601String(),
                              }).select('id, created_at').single();

                              if (_socketConnected && _waiterSocket != null) {
                                _waiterSocket!.write(jsonEncode({
                                  'type': 'NEW_KOT',
                                  'table': parcelId,
                                  'waiter_id': widget.staffId,
                                  'items': newOrderItems,
                                  'id': createdKot['id'],
                                  'created_at': createdKot['created_at'],
                                }) + "\n");
                              }
                            } catch (error) {
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('पार्सल KOT सेव नहीं हुआ: $error')),
                                );
                              }
                              return;
                            }

                            if (mounted) Navigator.pop(context);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('📦 पार्सल KOT किचन भेजा गया!'), backgroundColor: Colors.deepOrange),
                            );
                          },
                    child: const Text('पार्सल KOT भेजें ➔', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                  ),
                )
              ],
            ),
          );
        },
      ),
    );
  }

  void _logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    if (mounted) {
      Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const AppGateway()), (r) => false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppBar(
          title: Text('वेटर: ${widget.staffId}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          backgroundColor: Colors.orange,
          actions: [
            IconButton(
              icon: const Icon(Icons.takeout_dining, color: Colors.white),
              tooltip: 'पार्सल KOT',
              onPressed: _openWaiterParcelSheet,
            ),
            IconButton(
              icon: const Icon(Icons.sync, color: Colors.white),
              tooltip: 'री-कनेक्ट वाई-फ़ाई',
              onPressed: _connectToSocket,
            ),
            IconButton(icon: const Icon(Icons.logout, color: Colors.white), onPressed: _logout),
          ],
        ),
        body: Column(
          children: [
            if (_readyTablesAlert.isNotEmpty)
              Container(
                color: Colors.green.shade800,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    const Icon(Icons.restaurant, color: Colors.yellowAccent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '🔔 तैयार भोजन: टेबल T-${_readyTablesAlert.join(", T-")}',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                    ),
                    InkWell(
                      onTap: () => setState(() => _readyTablesAlert.clear()),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(4)),
                        child: const Text('साफ़ करें', style: TextStyle(color: Colors.white, fontSize: 11)),
                      ),
                    ),
                  ],
                ),
              ),

            if (pendingQrOrders.isNotEmpty)
              Container(
                color: Colors.deepOrange.shade50,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    const Icon(Icons.qr_code_scanner, color: Colors.deepOrange),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${pendingQrOrders.length} ग्राहक QR ऑर्डर वेटर पुष्टि की प्रतीक्षा में',
                        style: const TextStyle(color: Colors.deepOrange, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ),
                    ElevatedButton(
                      onPressed: _openWaiterQrOrdersSheet,
                      style: ElevatedButton.styleFrom(backgroundColor: Colors.deepOrange),
                      child: const Text('जाँचें', style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ),
              ),

            if (_incentiveActive)
              Container(
                color: Colors.amber.shade100,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                child: Row(
                  children: [
                    const Icon(Icons.bolt, color: Colors.deepOrange, size: 18),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '🔥 धमाका ऑफर: हर ऑर्डर पर ${_incentivePct.toInt()}% इंसेंटिव चालू है!',
                        style: const TextStyle(color: Colors.deepOrange, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),

            Container(
              color: _socketConnected ? Colors.green.shade700 : Colors.blueGrey.shade800,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween, // Syntax error resolved here
                children: [
                  Text(_socketConnected ? '🟢 हॉटस्पॉट कनेक्टेड' : '⚪ वाई-फ़ाई स्कैन...',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                  const Text('लोकल LAN', style: TextStyle(color: Colors.white70, fontSize: 11)),
                ],
              ),
            ),

            Expanded(
              child: GridView.builder(
                padding: const EdgeInsets.all(12),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3, crossAxisSpacing: 10, mainAxisSpacing: 10),
                itemCount: widget.tables,
                itemBuilder: (ctx, i) {
                  int tbl = i + 1;
                  bool isOccupied = liveTables.containsKey(tbl) && liveTables[tbl]!.isNotEmpty;
                  String st = tableStatus[tbl] ?? '';
                  Color c = st == 'bill_ready'
                      ? Colors.purple
                      : (isOccupied ? Colors.red : Colors.green);
                  String txt = st == 'bill_ready' ? 'बिल तैयार' : (isOccupied ? 'रनिंग' : 'खाली');

                  return InkWell(
                    onTap: () => _openOrderSheet(tbl),
                    child: Container(
                      decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(10)),
                      child: Center(
                          child: Text('T-$tbl\n$txt',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold))),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =========================================================================
// 7. Full Cook App (KDS - Live Cooking Timer, Ration Demand & Undo)
// =========================================================================
class FullCookApp extends StatefulWidget {
  final String storeCode, staffId, staffPin;
  const FullCookApp({
    super.key,
    required this.storeCode,
    required this.staffId,
    required this.staffPin,
  });
  @override
  State<FullCookApp> createState() => _FullCookAppState();
}

class _FullCookAppState extends State<FullCookApp> {
  String _counterIp = '192.168.43.1';
  bool _socketConnected = false;
  bool _socketConnecting = false;
  Socket? _cookSocket;
  List<Map<String, dynamic>> kitchenOrders = [];
  final Set<String> _spokenOrderKots = {};
  final Set<String> _seenKotIds = {};
  Timer? _cookSyncTimer;

  Map<String, dynamic>? _lastReadyOrder;

  @override
  void initState() {
    super.initState();
    _initNetworkAndSync();

    _cookSyncTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (!_socketConnected) _connectToSocket();
      _syncFromCloud();
    });

    WidgetsBinding.instance.addPostFrameCallback((_) => checkForAppUpdates(context));
  }

  @override
  void dispose() {
    _cookSyncTimer?.cancel();
    _cookSocket?.destroy();
    super.dispose();
  }

  void _initNetworkAndSync() async {
    final prefs = await SharedPreferences.getInstance();
    _counterIp = prefs.getString('saved_counter_ip') ?? '192.168.43.1';
    _connectToSocket();
    _syncFromCloud();
  }

  void _connectToSocket() async {
    if (_socketConnecting || _socketConnected || widget.staffPin.trim().isEmpty) {
      return;
    }
    _socketConnecting = true;
    try {
      final socket = await Socket.connect(
        _counterIp,
        tcpServerPort,
        timeout: const Duration(seconds: 2),
      );
      _cookSocket = socket;
      final authCompleter = Completer<bool>();

      decodeJsonLines(socket).listen(
        (msg) {
          try {
            if (msg['type'] == 'AUTH_CHALLENGE') {
              final proof = LanClientAuthorization.createProof(
                pin: widget.staffPin,
                nonce: msg['nonce']?.toString() ?? '',
              );
              socket.write(
                jsonEncode({'type': 'AUTH_PROOF', 'proof': proof}) + "\n",
              );
              unawaited(socket.flush());
            } else if (msg['type'] == 'AUTH_RESULT') {
              final success = msg['success'] == true;
              if (!authCompleter.isCompleted) {
                authCompleter.complete(success);
              }
              if (success && mounted) {
                setState(() => _socketConnected = true);
              }
            } else if (msg['type'] == 'NEW_KOT' && mounted) {
              final int tbl = msg['table'];
              final newKotMap = Map<String, dynamic>.from(msg);
              newKotMap['created_at'] =
                  msg['created_at'] ?? DateTime.now().toIso8601String();
              final kotId = newKotMap['id']?.toString();
              final isNewKot = kotId == null || _seenKotIds.add(kotId);
              if (isNewKot) {
                if (kotId != null) _spokenOrderKots.add(kotId);
                setState(() => kitchenOrders.insert(0, newKotMap));
                if (tbl >= 900) {
                  VoiceService.speak("नया पार्सल ऑर्डर आया है");
                } else {
                  VoiceService.speak("टेबल $tbl पर नया ऑर्डर आया है");
                }
              }
            } else if (msg['type'] == 'TABLE_SHIFT' && mounted) {
              final int fromTbl = msg['from_table'];
              final int toTbl = msg['to_table'];
              setState(() {
                for (var ord in kitchenOrders) {
                  if (ord['table'] == fromTbl) {
                    ord['table'] = toTbl;
                  }
                }
              });
              VoiceService.speak("टेबल $fromTbl का ऑर्डर टेबल $toTbl पर शिफ्ट हुआ");
            }
          } catch (_) {
            if (!authCompleter.isCompleted) authCompleter.complete(false);
          }
        },
        onDone: () {
          if (!authCompleter.isCompleted) authCompleter.complete(false);
          if (mounted) setState(() => _socketConnected = false);
        },
        onError: (_) {
          if (!authCompleter.isCompleted) authCompleter.complete(false);
          if (mounted) setState(() => _socketConnected = false);
        },
      );

      socket.write(
        jsonEncode({
              'type': 'AUTH_HELLO',
              'store_code': widget.storeCode,
              'role': 'cook',
              'staff_id': widget.staffId,
            }) +
            "\n",
      );
      await socket.flush();
      final authenticated = await authCompleter.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => false,
      );
      if (!authenticated) {
        socket.destroy();
        if (identical(_cookSocket, socket)) _cookSocket = null;
        if (mounted) setState(() => _socketConnected = false);
      }
    } catch (_) {
      if (mounted) setState(() => _socketConnected = false);
    } finally {
      _socketConnecting = false;
    }
  }

  void _syncFromCloud() async {
    try {
      final res = await Supabase.instance.client
          .from('hotel_kots')
          .select()
          .eq('store_code', widget.storeCode)
          .eq('status', 'pending')
          .order('created_at', ascending: false);

      if (mounted) {
        List<Map<String, dynamic>> loaded = [];
        for (var r in res) {
          String id = r['id'];
          int tbl = r['table_no'];

          dynamic rawItems = r['items'];
          List items = (rawItems is List) ? rawItems : [];
          if (rawItems is String) {
            try { items = jsonDecode(rawItems); } catch (_) {}
          }

          loaded.add({
            'id': id,
            'table': tbl,
            'items': items,
            'created_at': r['created_at'],
          });
          _seenKotIds.add(id);

          if (!_spokenOrderKots.contains(id)) {
            _spokenOrderKots.add(id);
            if (tbl >= 900) {
              VoiceService.speak("नया पार्सल ऑर्डर आया है");
            } else {
              VoiceService.speak("टेबल $tbl पर नया ऑर्डर आया है");
            }
          }
        }
        setState(() => kitchenOrders = loaded);
      }
    } catch (_) {}
  }

  void _openRationDemandDialog() {
    final itemCtrl = TextEditingController();
    final qtyCtrl = TextEditingController();
    String category = 'VEGETABLE';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (c, setDState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: const Row(
            children: [
              Icon(Icons.shopping_cart, color: Colors.teal),
              SizedBox(width: 8),
              Text('🛒 रसोई राशन मांग भेजें', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                value: category,
                decoration: const InputDecoration(labelText: 'श्रेणी (Category)', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'VEGETABLE', child: Text('🥦 सब्जी मंडी')),
                  DropdownMenuItem(value: 'DAIRY', child: Text('🥛 डेयरी (दूध, पनीर, दही)')),
                  DropdownMenuItem(value: 'GROCERY', child: Text('🌾 किराना व मसाले')),
                  DropdownMenuItem(value: 'GAS', child: Text('🔥 गैस सिलेंडर')),
                  DropdownMenuItem(value: 'OTHER', child: Text('📦 अन्य सामग्री')),
                ],
                onChanged: (val) {
                  if (val != null) setDState(() => category = val);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: itemCtrl,
                decoration: const InputDecoration(labelText: 'सामग्री का नाम (उदा. पनीर)', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: qtyCtrl,
                decoration: const InputDecoration(labelText: 'मात्रा (उदा. 2 किलो / 1 पैकेट)', border: OutlineInputBorder()),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('रद्द')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.teal),
              onPressed: () async {
                final itName = itemCtrl.text.trim();
                final qty = qtyCtrl.text.trim();
                if (itName.isEmpty || qty.isEmpty) return;

                Navigator.pop(ctx);

                final demandData = {
                  'store_code': widget.storeCode,
                  'item_name': itName,
                  'quantity': qty,
                  'vendor_category': category,
                  'is_received': false,
                  'created_at': DateTime.now().toIso8601String(),
                };

                try {
                  await Supabase.instance.client.from('ration_demands').insert(demandData);
                } catch (_) {}

                if (_socketConnected && _cookSocket != null) {
                  try {
                    _cookSocket!.write(jsonEncode({
                      'type': 'RATION_DEMAND',
                      'item': itName,
                      'qty': qty,
                      'staff_id': widget.staffId,
                    }) + "\n");
                  } catch (_) {}
                }

                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('✅ $itName ($qty) की मांग काउंटर को भेज दी गई!'), backgroundColor: Colors.teal),
                );
              },
              child: const Text('मांग भेजें', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _queueOfflineKotStatus(String kotId, String status, {
    String? readyAt,
    int? actualPrepMinutes,
  }) async {
    await OfflineDatabase.instance.enqueue(
      id: '$kotId-status-$status',
      storeCode: widget.storeCode,
      entity: 'hotel_kots_update',
      payload: {
        'id': kotId,
        'status': status,
        'ready_at': status == 'ready' ? (readyAt ?? DateTime.now().toIso8601String()) : null,
        'actual_prep_minutes': status == 'ready' ? actualPrepMinutes : null,
      },
    );
  }

  void _markOrderReady(int index) async {
    final order = kitchenOrders[index];
    setState(() {
      _lastReadyOrder = Map<String, dynamic>.from(order);
      kitchenOrders.removeAt(index);
    });

    if (_socketConnected && _cookSocket != null) {
      try {
        _cookSocket!.write(jsonEncode({
          'type': 'ORDER_READY',
          'table': order['table'],
          'staff_id': widget.staffId,
        }) + "\n");
      } catch (_) {}
    }

    if (order['id'] != null) {
      final kotId = order['id'].toString();
      final createdAt = DateTime.tryParse(order['created_at']?.toString() ?? '') ?? DateTime.now();
      try {
        await KitchenLearningService.recordKotCompletionAndLearn(
          storeCode: widget.storeCode,
          kotId: kotId,
          createdAt: createdAt,
        );
      } catch (error) {
        debugPrint('Kitchen learning update deferred: $error');
      }
      final readyAt = DateTime.now();
      final actualPrepMinutes = readyAt.difference(createdAt).inMinutes.clamp(0, 1440).toInt();
      try {
        final readyRows = await Supabase.instance.client
            .from('hotel_kots')
            .update({
              'status': 'ready',
              'ready_at': readyAt.toIso8601String(),
              'actual_prep_minutes': actualPrepMinutes,
            })
            .eq('id', kotId)
            .select('id');
        if ((readyRows as List).isEmpty) {
          throw StateError('KOT $kotId सर्वर पर नहीं मिला; स्थिति अपडेट नहीं हुई।');
        }
      } catch (error) {
        await _queueOfflineKotStatus(kotId, 'ready',
          readyAt: readyAt.toIso8601String(),
          actualPrepMinutes: actualPrepMinutes,
        );
        debugPrint('KOT ready status queued for cloud sync: $error');
      }
    }

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('टेबल T-${order['table']} तैयार मार्क हुआ'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'वापस लाएं (Undo)',
          textColor: Colors.yellowAccent,
          onPressed: _undoReadyKot,
        ),
      ),
    );
  }

  void _undoReadyKot() async {
    if (_lastReadyOrder == null) return;
    final order = _lastReadyOrder!;
    setState(() {
      kitchenOrders.insert(0, order);
      _lastReadyOrder = null;
    });

    if (order['id'] != null) {
      final kotId = order['id'].toString();
      try {
        final pendingRows = await Supabase.instance.client
            .from('hotel_kots')
            .update({
              'status': 'pending',
              'ready_at': null,
              'actual_prep_minutes': null,
            })
            .eq('id', kotId)
            .select('id');
        if ((pendingRows as List).isEmpty) {
          throw StateError('KOT $kotId सर्वर पर नहीं मिला; Undo स्थिति सिंक नहीं हुई।');
        }
      } catch (error) {
        await _queueOfflineKotStatus(kotId, 'pending');
        debugPrint('KOT undo status queued for cloud sync: $error');
      }
    }
  }

  void _logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    if (mounted) {
      Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const AppGateway()), (r) => false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('कुक KDS (किचन)', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          backgroundColor: Colors.teal,
          actions: [
            IconButton(
              icon: const Icon(Icons.shopping_cart_checkout, color: Colors.yellowAccent),
              tooltip: 'राशन मांग भेजें',
              onPressed: _openRationDemandDialog,
            ),
            IconButton(
              icon: const Icon(Icons.sync, color: Colors.white),
              tooltip: 'री-कनेक्ट वाई-फ़ाई',
              onPressed: _connectToSocket,
            ),
            IconButton(icon: const Icon(Icons.logout, color: Colors.white), onPressed: _logout),
          ],
        ),
        body: Column(
          children: [
            Container(
              color: _socketConnected ? Colors.teal.shade800 : Colors.blueGrey.shade800,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_socketConnected ? '🟢 हॉटस्पॉट सर्वर कनेक्टेड' : '⚪ वाई-फ़ाई स्कैन...',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                  const Text('ऑटो-सिंक चालू', style: TextStyle(color: Colors.white70, fontSize: 11)),
                ],
              ),
            ),
            Expanded(
              child: kitchenOrders.isEmpty
                  ? const Center(child: Text('कोई नया KOT नहीं है 👨‍🍳', style: TextStyle(fontSize: 16)))
                  : ListView.builder(
                      padding: const EdgeInsets.all(8),
                      itemCount: kitchenOrders.length,
                      itemBuilder: (ctx, i) {
                        final ord = kitchenOrders[i];
                        final items = ord['items'] as List;
                        final bool isParcel = ord['table'] >= 900;

                        final DateTime orderTime = DateTime.tryParse(ord['created_at']?.toString() ?? '') ?? DateTime.now();
                        final int minutesPassed = DateTime.now().difference(orderTime).inMinutes;
                        final bool isDelayed = minutesPassed >= 15;

                        return Card(
                          elevation: isDelayed ? 4 : 2,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(color: isDelayed ? Colors.red : Colors.transparent, width: 2),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Row(
                                      children: [
                                        Text(
                                          isParcel ? '📦 पार्सल: P-${ord['table'] - 900}' : 'टेबल: T-${ord['table']}',
                                          style: TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold,
                                            color: isParcel ? Colors.deepOrange : Colors.teal,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: isDelayed ? Colors.red.shade100 : Colors.grey.shade200,
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Text(
                                            '$minutesPassed मिनट पहले',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.bold,
                                              color: isDelayed ? Colors.red.shade900 : Colors.black87,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                          backgroundColor: isParcel ? Colors.deepOrange : Colors.teal),
                                      onPressed: () => _markOrderReady(i),
                                      child: const Text('तैयार ✓', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                                    ),
                                  ],
                                ),
                                const Divider(),
                                ...items.map((it) => Text('${it['name']} x ${it['qty']}',
                                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500))),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
