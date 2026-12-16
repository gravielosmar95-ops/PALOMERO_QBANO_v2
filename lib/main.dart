import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';

const navy = Color(0xFF080D1A);
const blue = Color(0xFF168CFF);
const red = Color(0xFFFF35B8); // rosa para HEMBRAS
const bg = Color(0xFF03060D);
const muted = Color(0xFFA9B6CE);
const panel = Color(0xFF0D1424);
const line = Color(0xFF254A82);
const yellow = Color(0xFFFFD21F);
const purple = Color(0xFF9B35FF);
const cyan = Color(0xFF18D4FF);
final alarmPlugin = FlutterLocalNotificationsPlugin();
Future<void> _initAlarms() async {
  tzdata.initializeTimeZones();
  try {
    // Obtener la zona IANA real del teléfono; tz.local por defecto puede ser UTC.
    final deviceTimeZone = await FlutterTimezone.getLocalTimezone();
    tz.setLocalLocation(tz.getLocation(deviceTimeZone.identifier));
    debugPrint('Zona horaria de PALOMERO QBANO: ${deviceTimeZone.identifier}');
  } catch (e) {
    // No ocultar el fallo: permite identificar por qué una alarma podría salir desplazada.
    debugPrint('No se pudo leer la zona horaria del teléfono: $e');
    rethrow;
  }

  await alarmPlugin.initialize(
    const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    ),
    onDidReceiveNotificationResponse: (response) async {
      if (response.actionId == 'STOP_ALARM' && response.id != null) {
        await alarmPlugin.cancel(response.id!);
      }
    },
  );

  final androidPlugin =
      alarmPlugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  if (androidPlugin != null) {
    // Canal v9: canal nuevo para no heredar ajustes silenciosos del canal anterior.
    // No se borran canales anteriores ni se alteran preferencias del usuario.
    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        'palomero_health_alarm_clock_v10',
        'Alarmas del palomar',
        description: 'Alarmas audibles del almanaque y cuidados del palomar',
        importance: Importance.max,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('palomero_alarm'),
        audioAttributesUsage: AudioAttributesUsage.alarm,
        enableVibration: true,
        showBadge: true,
      ),
    );
  }
}
Future<bool> _requestAlarmPermissions(BuildContext context) async {
  if (!Platform.isAndroid) return true;
  final android = alarmPlugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  if (android == null) return false;
  final notifications = await android.requestNotificationsPermission();
  final enabled = notifications ?? (await android.areNotificationsEnabled()) ?? true;
  if (!enabled) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Debes permitir las notificaciones para activar las alarmas.')));
    }
    return false;
  }
  var exact = await android.canScheduleExactNotifications() ?? false;
  if (!exact) {
    await android.requestExactAlarmsPermission();
    exact = await android.canScheduleExactNotifications() ?? false;
  }
  if (!exact && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se autorizó la alarma exacta. El evento se guardará sin alarma.')));
  }
  return exact;
}
Future<void> _scheduleReminder(Map<String, dynamic> r) async {
  final dateText = (r['date'] ?? '').toString().trim();
  final timeText = (r['time'] ?? '09:00').toString().trim();
  final dt = DateTime.tryParse('${dateText}T${timeText}:00');
  if (dt == null) {
    throw FormatException('La fecha o la hora no tienen un formato válido.');
  }
  if (!dt.isAfter(DateTime.now())) {
    throw StateError('La fecha y la hora deben ser futuras.');
  }
  final rawId = r['notificationId'] as num?;
  // Hash determinista: String.hashCode puede cambiar entre ejecuciones de la app.
  final stableId = r['id'].toString().codeUnits.fold<int>(17, (value, unit) => (value * 31 + unit) & 0x7fffffff);
  final id = rawId?.toInt() ?? (stableId == 0 ? 1 : stableId);
  await alarmPlugin.zonedSchedule(
    id,
    r['title']?.toString() ?? 'PALOMERO QBANO',
    r['note']?.toString().isNotEmpty == true
        ? r['note'].toString()
        : 'Tienes una actividad programada para tu palomar.',
    tz.TZDateTime.from(dt, tz.local),
    const NotificationDetails(
      android: AndroidNotificationDetails(
        'palomero_health_alarm_clock_v10',
        'Alarmas del palomar',
        channelDescription: 'Sonido de despertador para los cuidados del palomar',
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.alarm,
        playSound: true,
        sound: RawResourceAndroidNotificationSound('palomero_alarm'),
        audioAttributesUsage: AudioAttributesUsage.alarm,
        enableVibration: true,
        fullScreenIntent: true,
        visibility: NotificationVisibility.public,
        ongoing: true,
        autoCancel: false,
        showWhen: true,
        ticker: 'Alarma de PALOMERO QBANO',
        actions: <AndroidNotificationAction>[
          AndroidNotificationAction(
            'STOP_ALARM',
            'DETENER',
            showsUserInterface: false,
            cancelNotification: true,
          ),
        ],
      ),
    ),
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
    payload: r['id']?.toString(),
  );
  final pending = await alarmPlugin.pendingNotificationRequests();
  if (!pending.any((request) => request.id == id)) {
    throw StateError('Android no confirmó que la alarma quedara programada.');
  }
}

Future<String?> _persistMedia(XFile? file, String folder) async {
  if (file == null) return null;
  final root = await getApplicationDocumentsDirectory();
  final dir = Directory('${root.path}/$folder');
  await dir.create(recursive: true);
  final sourceName = file.name.isNotEmpty ? file.name : file.path;
  final dot = sourceName.lastIndexOf('.');
  final extension = dot >= 0 ? sourceName.substring(dot).toLowerCase() : '';
  final safeExtension = extension.length >= 2 && extension.length <= 6
      ? extension
      : (folder.contains('video') ? '.mp4' : '.jpg');
  final target = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}$safeExtension');
  await target.writeAsBytes(await file.readAsBytes(), flush: true);
  if (!await target.exists() || await target.length() == 0) {
    throw FileSystemException('El archivo no se guardó correctamente.', target.path);
  }
  return target.path;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _initAlarms();
  runApp(const PalomeroApp());
}

class PalomeroApp extends StatelessWidget {
  const PalomeroApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'PALOMERO QBANO',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(useMaterial3: true, scaffoldBackgroundColor: bg,
      colorScheme: ColorScheme.fromSeed(seedColor: blue, brightness: Brightness.dark),
      appBarTheme: const AppBarTheme(backgroundColor: navy, foregroundColor: Colors.white, elevation: 0),
      // Diseño plano y sencillo, sin relieve ni sombras.
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          padding: const MaterialStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.symmetric(horizontal: 20, vertical: 15)),
          elevation: const MaterialStatePropertyAll<double>(0),
          shadowColor: const MaterialStatePropertyAll<Color>(Colors.transparent),
          backgroundColor: MaterialStateProperty.resolveWith((states) =>
            states.contains(MaterialState.disabled) ? const Color(0xFF555555) : blue),
          foregroundColor: const MaterialStatePropertyAll<Color>(Colors.white),
          side: const MaterialStatePropertyAll<BorderSide>(BorderSide(color: Color(0xFF303030), width: 1)),
          shape: MaterialStatePropertyAll<OutlinedBorder>(RoundedRectangleBorder(borderRadius: BorderRadius.circular(15))),
          animationDuration: const Duration(milliseconds: 140),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ButtonStyle(
          padding: const MaterialStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.symmetric(horizontal: 20, vertical: 15)),
          elevation: const MaterialStatePropertyAll<double>(0),
          shadowColor: const MaterialStatePropertyAll<Color>(Colors.transparent),
          backgroundColor: MaterialStatePropertyAll<Color>(navy),
          foregroundColor: const MaterialStatePropertyAll<Color>(Colors.white),
          side: const MaterialStatePropertyAll<BorderSide>(BorderSide(color: Color(0xFF303030), width: 1)),
          shape: MaterialStatePropertyAll<OutlinedBorder>(RoundedRectangleBorder(borderRadius: BorderRadius.circular(15))),
          animationDuration: const Duration(milliseconds: 140),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: ButtonStyle(
          padding: const MaterialStatePropertyAll<EdgeInsetsGeometry>(EdgeInsets.symmetric(horizontal: 18, vertical: 13)),
          elevation: const MaterialStatePropertyAll<double>(0),
          shadowColor: const MaterialStatePropertyAll<Color>(Colors.transparent),
          foregroundColor: const MaterialStatePropertyAll<Color>(blue),
          side: const MaterialStatePropertyAll<BorderSide>(BorderSide(color: Color(0xFF303030), width: 1)),
          shape: MaterialStatePropertyAll<OutlinedBorder>(RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
          animationDuration: const Duration(milliseconds: 140),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: ButtonStyle(
          foregroundColor: const MaterialStatePropertyAll<Color>(blue),
          shape: MaterialStatePropertyAll<OutlinedBorder>(RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
          animationDuration: const Duration(milliseconds: 140),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: blue,
        foregroundColor: Colors.white,
        elevation: 0,
        highlightElevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17), side: const BorderSide(color: Color(0xFF303030), width: 1)),
      ),
      navigationBarTheme: NavigationBarThemeData(backgroundColor: navy, indicatorColor: blue.withOpacity(.24), elevation: 10,
        labelTextStyle: MaterialStateProperty.resolveWith((states)=>TextStyle(color:states.contains(MaterialState.selected)?red:Colors.white,fontSize:10,fontWeight:FontWeight.w700)),
        iconTheme: MaterialStateProperty.resolveWith((states)=>IconThemeData(color:states.contains(MaterialState.selected)?red:Colors.white))),
      inputDecorationTheme: InputDecorationTheme(filled: true, fillColor: const Color(0xFF101B30), labelStyle: const TextStyle(color: Colors.white70), hintStyle: const TextStyle(color: Colors.white54),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none))),
    home: const ActivationGate(),
  );
}


Future<void> _exportPalomeroBackup(BuildContext context, Map<String,dynamic> data) async {
  showDialog<void>(context:context,barrierDismissible:false,builder:(_)=>const AlertDialog(
    content:Row(children:[CircularProgressIndicator(),SizedBox(width:16),Expanded(child:Text('Preparando copia de seguridad...'))]),
  ));
  try {
    final archive=Archive();
    final mediaPaths=<String,String>{};
    final usedNames=<String>{};
    Future<void> addMedia(dynamic rawPath,String folder) async {
      if(rawPath is! String || rawPath.isEmpty || mediaPaths.containsKey(rawPath)) return;
      final file=File(rawPath);
      if(!await file.exists()) return;
      final original=file.uri.pathSegments.isNotEmpty?file.uri.pathSegments.last:'archivo';
      final dot=original.lastIndexOf('.');
      final stem=dot>0?original.substring(0,dot):original;
      final ext=dot>0?original.substring(dot):'';
      var name=original;
      var n=2;
      while(usedNames.contains('${folder}/${name}')) { name='${stem}_${n}${ext}'; n++; }
      usedNames.add('${folder}/${name}');
      final relative='${folder}/${name}';
      final bytes=await file.readAsBytes();
      archive.addFile(ArchiveFile('PALOMERO_QBANO/${relative}',bytes.length,bytes));
      mediaPaths[rawPath]=relative;
    }
    for(final bird in (data['birds'] as List? ?? [])) {
      if(bird is Map) {
        await addMedia(bird['photo'],'Fotos/Palomas');
        for(final extraPhoto in (bird['photos'] as List? ?? [])) {
          await addMedia(extraPhoto,'Fotos/Palomas');
        }
      }
    }
    for(final capture in (data['captures'] as List? ?? [])) {
      if(capture is Map) {
        await addMedia(capture['photo'],'Fotos/Capturas');
        await addMedia(capture['video'],'Videos/Capturas');
      }
    }
    await addMedia(data['logo'],'Logo');
    dynamic portable(dynamic value) {
      if(value is Map) return value.map((key,val)=>MapEntry(key.toString(),portable(val)));
      if(value is List) return value.map(portable).toList();
      if(value is String && mediaPaths.containsKey(value)) return mediaPaths[value];
      return value;
    }
    final exportedData=portable(jsonDecode(jsonEncode(data)));
    void addJson(String path,dynamic value) {
      final bytes=utf8.encode(const JsonEncoder.withIndent('  ').convert(value));
      archive.addFile(ArchiveFile('PALOMERO_QBANO/$path',bytes.length,bytes));
    }
    addJson('Registros/datos_palomero.json',exportedData);
    addJson('Palomas/palomas.json',exportedData['birds']??[]);
    addJson('Parejas/parejas.json',exportedData['pairs']??[]);
    addJson('Capturas/capturas.json',exportedData['captures']??[]);
    addJson('Salud/recordatorios_y_tratamientos.json',exportedData['reminders']??[]);
    final mediaIndex=utf8.encode(const JsonEncoder.withIndent('  ').convert(mediaPaths.map((k,v)=>MapEntry(k,v))));
    archive.addFile(ArchiveFile('PALOMERO_QBANO/Registros/referencias_multimedia.json',mediaIndex.length,mediaIndex));
    final readme=utf8.encode('COPIA DE SEGURIDAD PALOMERO QBANO\n\nIncluye los registros de palomas, parejas, capturas y salud, junto con las fotos, vídeos y el logo que todavía estén disponibles en el dispositivo.\n\nLos datos están en Registros/datos_palomero.json. Las rutas de fotos y vídeos dentro de ese archivo son relativas a esta carpeta.\n');
    archive.addFile(ArchiveFile('PALOMERO_QBANO/Documentos/LEEME.txt',readme.length,readme));
    final zipped=ZipEncoder().encode(archive);
    if(zipped==null) throw Exception('No se pudo crear el archivo ZIP.');
    final temp=await getTemporaryDirectory();
    final now=DateTime.now();
    final stamp='${now.year}${now.month.toString().padLeft(2,'0')}${now.day.toString().padLeft(2,'0')}_${now.hour.toString().padLeft(2,'0')}${now.minute.toString().padLeft(2,'0')}';
    final output=File('${temp.path}/PALOMERO_QBANO_${stamp}.zip');
    await output.writeAsBytes(zipped,flush:true);
    if(context.mounted) Navigator.of(context,rootNavigator:true).pop();
    await Share.shareXFiles([XFile(output.path)],text:'Copia completa de PALOMERO QBANO');
  } catch(e) {
    if(context.mounted) {
      Navigator.of(context,rootNavigator:true).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('No se pudo exportar la copia: $e')));
    }
  }
}

Future<void> _importPalomeroBackup(
  BuildContext context,
  Future<void> Function(Map<String, dynamic>) onRestore,
) async {
  final confirm = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Restaurar copia de seguridad'),
      content: const Text(
        'La restauración reemplazará los registros actuales por los de la copia. '
        'Asegúrate de conservar una copia de los datos actuales antes de continuar.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCELAR')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('CONTINUAR')),
      ],
    ),
  );
  if (confirm != true || !context.mounted) return;

  try {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      withData: false, // leer por ruta (más fiable con ZIP grandes)
    );
    if (picked == null || picked.files.isEmpty) return;

    final path = picked.files.single.path;
    if (path == null || path.isEmpty) {
      throw Exception('No se pudo obtener la ruta del archivo ZIP.');
    }

    final zipFile = File(path);
    if (!await zipFile.exists()) {
      throw Exception('El archivo ZIP no existe o no se puede leer.');
    }
    final bytes = await zipFile.readAsBytes();
    if (bytes.isEmpty) {
      throw Exception('El archivo ZIP está vacío.');
    }

    final archive = ZipDecoder().decodeBytes(bytes);
    final entries = <String, ArchiveFile>{};

    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      var name = entry.name.replaceAll('\\', '/');
      while (name.startsWith('/')) {
        name = name.substring(1);
      }
      // Quitar el prefijo raíz si existe
      if (name.startsWith('PALOMERO_QBANO/')) {
        name = name.substring('PALOMERO_QBANO/'.length);
      }
      if (name.isEmpty || name.split('/').contains('..')) continue;
      entries[name] = entry;
    }

    // Buscar el JSON principal de forma flexible
    ArchiveFile? dataEntry;
    for (final key in entries.keys) {
      final lower = key.toLowerCase();
      if (lower == 'registros/datos_palomero.json' ||
          lower.endsWith('/registros/datos_palomero.json') ||
          lower.endsWith('datos_palomero.json')) {
        dataEntry = entries[key];
        break;
      }
    }
    if (dataEntry == null) {
      final available = entries.keys.take(15).join(', ');
      throw Exception(
        'El ZIP no contiene Registros/datos_palomero.json.\n'
        'Archivos encontrados: $available',
      );
    }

    final decoded = jsonDecode(utf8.decode(dataEntry.content as List<int>));
    if (decoded is! Map) {
      throw Exception('El archivo de datos de la copia no tiene un formato válido.');
    }
    final restored = Map<String, dynamic>.from(decoded);
    for (final key in ['birds', 'pairs', 'captures', 'reminders']) {
      if (restored[key] != null && restored[key] is! List) {
        throw Exception('La sección "$key" de la copia está dañada.');
      }
      restored[key] ??= <dynamic>[];
    }

    // Restaurar archivos multimedia
    final root = await getApplicationDocumentsDirectory();
    final restoreStamp = DateTime.now().microsecondsSinceEpoch;
    // Cada restauración usa una carpeta propia: nunca borrar medios de una copia anterior.
    final mediaRoot = Directory('${root.path}/PALOMERO_QBANO_RESTAURADO_$restoreStamp');
    await mediaRoot.create(recursive: true);

    final restoredPaths = <String, String>{}; // relative -> absolute local
    final byFileName = <String, String>{}; // solo nombre de archivo -> absolute

    for (final entry in entries.entries) {
      final relative = entry.key;
      final lower = relative.toLowerCase();
      if (!(lower.startsWith('fotos/') ||
          lower.startsWith('videos/') ||
          lower.startsWith('logo/'))) {
        continue;
      }
      final safeParts = relative.split('/');
      if (safeParts.any((part) => part.isEmpty || part == '.' || part == '..')) {
        continue;
      }

      final output = File('${mediaRoot.path}/$relative');
      await output.parent.create(recursive: true);
      final content = entry.value.content;
      if (content is List<int>) {
        await output.writeAsBytes(content, flush: true);
      } else {
        continue;
      }
      if (!await output.exists() || await output.length() == 0) continue;

      restoredPaths[relative] = output.path;
      restoredPaths[relative.replaceAll('\\', '/')] = output.path;
      // También indexar solo por nombre de archivo
      final fileName = safeParts.last;
      byFileName[fileName] = output.path;
      byFileName[fileName.toLowerCase()] = output.path;
    }

    // Remapeo robusto de rutas de medios
    String? resolveMediaPath(String original) {
      if (original.isEmpty) return original;
      var normalized = original.replaceAll('\\', '/');

      // Quitar prefijos comunes
      for (final prefix in [
        'PALOMERO_QBANO/',
        'PALOMERO_QBANO_RESTAURADO/',
      ]) {
        if (normalized.startsWith(prefix)) {
          normalized = normalized.substring(prefix.length);
        }
      }

      // 1. Coincidencia exacta de ruta relativa
      if (restoredPaths.containsKey(normalized)) {
        return restoredPaths[normalized];
      }

      // 2. Buscar si la ruta termina con alguna de las claves relativas
      for (final entry in restoredPaths.entries) {
        if (normalized.endsWith(entry.key) || entry.key.endsWith(normalized)) {
          return entry.value;
        }
      }

      // 3. Coincidencia solo por nombre de archivo
      final fileName = normalized.split('/').last;
      if (byFileName.containsKey(fileName)) {
        return byFileName[fileName];
      }
      if (byFileName.containsKey(fileName.toLowerCase())) {
        return byFileName[fileName.toLowerCase()];
      }

      // 4. Si ya es una ruta absoluta que existe en el dispositivo, dejarla
      try {
        if (File(original).existsSync()) return original;
      } catch (_) {}

      return original; // no se pudo mapear, se deja el valor original
    }

    dynamic remapMedia(dynamic value) {
      if (value is Map) {
        return value.map((key, val) => MapEntry(key.toString(), remapMedia(val)));
      }
      if (value is List) return value.map(remapMedia).toList();
      if (value is String) {
        // Solo intentar remapear si parece una ruta de foto/vídeo
        final lower = value.toLowerCase();
        if (lower.contains('.jpg') ||
            lower.contains('.jpeg') ||
            lower.contains('.png') ||
            lower.contains('.webp') ||
            lower.contains('.mp4') ||
            lower.contains('.mov') ||
            lower.contains('fotos/') ||
            lower.contains('videos/') ||
            lower.contains('/data/') ||
            lower.contains('palomero')) {
          return resolveMediaPath(value);
        }
      }
      return value;
    }

    final dataWithMedia = Map<String, dynamic>.from(remapMedia(restored) as Map);
    await onRestore(dataWithMedia);

    if (!context.mounted) return;
    final birdsCount = (dataWithMedia['birds'] as List?)?.length ?? 0;
    final capturesCount = (dataWithMedia['captures'] as List?)?.length ?? 0;
    final mediaCount = restoredPaths.length;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Copia restaurada: $birdsCount palomas, $capturesCount capturas, '
          '$mediaCount archivos multimedia.',
        ),
        duration: const Duration(seconds: 4),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo importar la copia: $e'),
          duration: const Duration(seconds: 6),
        ),
      );
    }
  }
}



const List<int> _activationSalt = <int>[
  0x0c, 0x02, 0xba, 0xff, 0x81, 0x07, 0x05, 0x22,
  0xbc, 0xa1, 0x25, 0x4e, 0x6e, 0xef, 0x8e, 0x9a,
];
const List<int> _activationVerifier = <int>[
  0xe6, 0xdc, 0xa7, 0xc4, 0x4e, 0x0a, 0x52, 0xd9,
  0x88, 0x65, 0xdd, 0x37, 0x9e, 0x3f, 0x13, 0xe2,
  0xad, 0x61, 0x82, 0xec, 0x52, 0xde, 0x3a, 0x28,
  0x03, 0xf7, 0x94, 0xa0, 0xd5, 0x9b, 0x37, 0x0a,
];
const int _activationRounds = 120000;

Future<List<int>> _deriveActivationVerifier(String password) async {
  final hmac = Hmac(sha256, utf8.encode(password));
  var u = hmac.convert(<int>[..._activationSalt, 0, 0, 0, 1]).bytes;
  final result = List<int>.from(u);
  for (var round = 1; round < _activationRounds; round++) {
    u = hmac.convert(u).bytes;
    for (var i = 0; i < result.length; i++) {
      result[i] ^= u[i];
    }
    if (round % 4000 == 0) {
      await Future<void>.delayed(Duration.zero);
    }
  }
  return result;
}

bool _activationMatches(List<int> candidate) {
  if (candidate.length != _activationVerifier.length) return false;
  var difference = 0;
  for (var i = 0; i < candidate.length; i++) {
    difference |= candidate[i] ^ _activationVerifier[i];
  }
  return difference == 0;
}

class ActivationGate extends StatefulWidget {
  const ActivationGate({super.key});

  @override
  State<ActivationGate> createState() => _ActivationGateState();
}

class _ActivationGateState extends State<ActivationGate> {
  final TextEditingController _password = TextEditingController();
  bool _checking = true;
  bool _busy = false;
  bool _obscure = true;
  bool _activated = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadActivation();
  }

  Future<void> _loadActivation() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _activated = prefs.getBool('palomero_qbano_activated_local_v1') == true;
      _checking = false;
    });
  }

  Future<void> _activate() async {
    if (_busy) return;
    final value = _password.text;
    if (value.isEmpty) {
      setState(() => _error = 'Escribe la contraseña para continuar.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final candidate = await _deriveActivationVerifier(value);
      if (_activationMatches(candidate)) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('palomero_qbano_activated_local_v1', true);
        if (!mounted) return;
        setState(() {
          _activated = true;
          _busy = false;
          _password.clear();
        });
      } else {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _error = 'La contraseña no es correcta. Inténtalo de nuevo.';
          _password.clear();
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'No se pudo verificar la contraseña. Inténtalo nuevamente.';
      });
    }
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(
        backgroundColor: bg,
        body: Center(child: CircularProgressIndicator(color: blue)),
      );
    }
    if (_activated) return const AppShell();

    return Scaffold(
      backgroundColor: bg,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: navy,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: line),
                  boxShadow: const [
                    BoxShadow(color: Colors.black38, blurRadius: 24, offset: Offset(0, 10)),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 82,
                      height: 82,
                      decoration: BoxDecoration(
                        color: blue.withOpacity(.16),
                        shape: BoxShape.circle,
                        border: Border.all(color: blue.withOpacity(.55)),
                      ),
                      child: const Icon(Icons.lock_outline, color: Color(0xFFD39BFF), size: 42),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'PALOMERO QBANO',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 1),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'ACTIVACIÓN DE LA APLICACIÓN',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFFD39BFF), fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Introduce tu contraseña maestra para activar PALOMERO QBANO en este teléfono. Solo tendrás que hacerlo una vez.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFFE9DFF0), height: 1.45, fontSize: 13),
                    ),
                    const SizedBox(height: 22),
                    TextField(
                      controller: _password,
                      obscureText: _obscure,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _activate(),
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                      decoration: InputDecoration(
                        labelText: 'Contraseña maestra',
                        prefixIcon: const Icon(Icons.key),
                        suffixIcon: IconButton(
                          onPressed: () => setState(() => _obscure = !_obscure),
                          icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                        ),
                        errorText: _error,
                      ),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _activate,
                        icon: _busy
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : const Icon(Icons.lock_open),
                        label: Text(_busy ? 'VERIFICANDO...' : 'ACTIVAR APLICACIÓN'),
                        style: FilledButton.styleFrom(backgroundColor: blue, padding: const EdgeInsets.symmetric(vertical: 16)),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'La activación se guarda localmente en este dispositivo y funciona sin internet.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted, fontSize: 11, height: 1.4),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});
  @override State<AppShell> createState() => _AppShellState();
}
class _AppShellState extends State<AppShell> {
  int tab = 0;
  int birdSection = 0;
  Map<String,dynamic> data = {'birds': [], 'pairs': [], 'captures': [], 'reminders': [], 'loft': 'TEAM CERRAO', 'logo': null, 'configured': false};
  bool ready = false;
  @override void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('palomero_qbano_data_v2');
    if (raw != null) { try { data = Map<String,dynamic>.from(jsonDecode(raw)); } catch (_) {} }
    data.putIfAbsent('birds', () => []); data.putIfAbsent('pairs', () => []); data.putIfAbsent('captures', () => []); data.putIfAbsent('reminders', () => []); data.putIfAbsent('logo',()=>null); data.putIfAbsent('configured',()=>false);
    await _refreshReminderAlarms();
    await _promoteChicks();
    if (mounted) { setState(() => ready = true); WidgetsBinding.instance.addPostFrameCallback((_) { if(mounted && data['configured']!=true) _firstSetup(); }); }
  }
  Future<void> _refreshReminderAlarms() async {
    final reminders = data['reminders'] as List;
    final android = alarmPlugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    // Si el permiso de alarmas exactas no está disponible, no cancelar ni desactivar
    // recordatorios guardados. El usuario puede concederlo desde Ajustes del teléfono.
    if (Platform.isAndroid && android != null) {
      final canSchedule = await android.canScheduleExactNotifications() ?? false;
      if (!canSchedule) return;
    }

    var changed = false;
    for (var i = 0; i < reminders.length; i++) {
      final item = reminders[i];
      if (item is! Map || item['alarm'] != true) continue;
      final reminder = Map<String, dynamic>.from(item);
      final oldId = (reminder['notificationId'] as num?)?.toInt();
      final stableId = reminder['id'].toString().codeUnits.fold<int>(
        17, (value, unit) => (value * 31 + unit) & 0x7fffffff,
      );
      final id = oldId ?? (stableId == 0 ? 1 : stableId);
      reminder['notificationId'] = id;
      try {
        // zonedSchedule con el mismo ID reemplaza la programación anterior.
        // No cancelamos primero: así un fallo no deja al usuario sin su alarma previa.
        await _scheduleReminder(reminder);
        if (oldId == null) {
          reminders[i] = reminder;
          changed = true;
        }
      } catch (e) {
        // No cambiar alarm=true a false automáticamente. Conservamos el recordatorio
        // y su ID para que pueda reintentarse; no ocultamos el fallo ni borramos datos.
        debugPrint('No se pudo reprogramar una alarma guardada: ' + e.toString());
      }
    }
    if (changed) await save();
  }
  Future<void> _promoteChicks() async {
    final now = DateTime.now();
    var changed = false;
    for (final bird in (data['birds'] as List)) {
      if (bird is! Map || bird['sex'] != 'Pichón') continue;
      final birth = DateTime.tryParse((bird['birth'] ?? '').toString());
      if (birth == null) continue;
      final ninthMonth = DateTime(birth.year, birth.month + 9, birth.day);
      if (!now.isBefore(ninthMonth)) {
        bird['sex'] = 'Macho';
        bird.remove('needsSex');
        changed = true;
      }
    }
    if (changed) await save();
  }
  Future<void> _firstSetup() async {
    final name=TextEditingController(text:(data['loft']??'').toString());
    String? logo;
    final ok=await showDialog<bool>(context:context,barrierDismissible:false,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(title:const Text('Configura tu palomar'),content:Column(mainAxisSize:MainAxisSize.min,children:[
      const Text('Escribe el nombre y selecciona el logo que aparecerán en la portada.'),
      const SizedBox(height:12),TextField(controller:name,decoration:const InputDecoration(labelText:'Nombre del palomar')),
      const SizedBox(height:12),OutlinedButton.icon(onPressed:()async{final x=await ImagePicker().pickImage(source:ImageSource.gallery,imageQuality:90);if(x!=null){final saved=await _persistMedia(x,'loft_logo');if(saved!=null)setDialog(()=>logo=saved);}},icon:const Icon(Icons.image),label:Text(logo==null?'SUBIR LOGO':'LOGO SELECCIONADO'))
    ]),actions:[FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('GUARDAR Y CONTINUAR'))])));
    if(ok==true){data['loft']=name.text.trim().isEmpty?'TEAM CERRAO':name.text.trim();data['logo']=logo;data['configured']=true;await save();}
  }
  List<Map<String,dynamic>> get birds => (data['birds'] as List).map((e)=>Map<String,dynamic>.from(e)).toList();
  List<Map<String,dynamic>> get pairs => (data['pairs'] as List).map((e)=>Map<String,dynamic>.from(e)).toList();
  List<Map<String,dynamic>> get captures => (data['captures'] as List).map((e)=>Map<String,dynamic>.from(e)).toList();
  Future<void> save() async { final p=await SharedPreferences.getInstance(); await p.setString('palomero_qbano_data_v2',jsonEncode(data)); if(mounted)setState((){}); }
  Future<void> importBackup() async {
    await _importPalomeroBackup(context, (restored) async {
      data
        ..clear()
        ..addAll(restored);
      await save();
      await _refreshReminderAlarms();
    });
  }
  Future<void> addBird() async { final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>BirdForm(birds:birds)); if(v!=null){data['birds']=[...birds,v];await save();} }
  Future<bool> editBird(Map<String,dynamic> bird) async { final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>BirdForm(initialBird:bird,birds:birds)); if(v==null)return false; data['birds']=birds.map((b)=>b['id']==bird['id']?v:b).toList(); await save(); return true; }
  Future<bool> editCapture(Map<String,dynamic> capture) async { final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>CaptureForm(birds:birds,initialCapture:capture)); if(v==null)return false; data['captures']=captures.map((c)=>c['id']==capture['id']?v:c).toList(); await save(); return true; }
  Future<void> addCapture({String? forBirdId}) async {
    if(birds.isEmpty){setState(()=>tab=1); ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Primero registra una paloma.')));return;}
    final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>CaptureForm(birds:birds,initialBirdId:forBirdId));
    if(v!=null){data['captures']=[...captures,v];await save();}
  }
  Future<void> addReminder() async {
    final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>const ReminderForm());
    if(v==null)return;
    if(v['alarm']==true){final ok=await _requestAlarmPermissions(context);v['alarm']=ok;if(ok){v['notificationId']=DateTime.now().microsecondsSinceEpoch.remainder(2147483647);try{await _scheduleReminder(v);}catch(e){v['alarm']=false;v.remove('notificationId');if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('El evento se guardó, pero la alarma NO quedó programada: $e')));}}}
    data['reminders']=[...(data['reminders'] as List),v];await save();
  }
  Future<void> editReminder(Map<String,dynamic> r) async {
    final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>ReminderForm(initialReminder:r));
    if(v==null)return;
    final old=(r['notificationId'] as num?)?.toInt();
    if(v['alarm']==true){
      final ok=await _requestAlarmPermissions(context);
      if(!ok)return;
      v['notificationId']=old??DateTime.now().microsecondsSinceEpoch.remainder(2147483647);
      try {
        // Reprogramar con el mismo ID reemplaza la alarma anterior.
        // Si falla, conservamos intactos el recordatorio y la alarma que ya existían.
        await _scheduleReminder(v);
      } catch(e) {
        if(mounted)ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content:Text('No se modificó el recordatorio: la nueva alarma no pudo programarse. La alarma anterior se conserva. Detalle: $e'))
        );
        return;
      }
    } else if(old!=null) {
      await alarmPlugin.cancel(old);
      v.remove('notificationId');
    }
    data['reminders']=(data['reminders'] as List).map((x)=>x['id']==r['id']?v:x).toList();
    await save();
  }
  Future<void> deleteReminder(Map<String,dynamic> r) async {
    final id=(r['notificationId'] as num?)?.toInt();if(id!=null)await alarmPlugin.cancel(id);
    data['reminders']=(data['reminders'] as List).where((x)=>x['id']!=r['id']).toList();await save();
  }
  Future<void> addPair() async {
    final m=birds.where((b)=>b['sex']=='Macho').toList(), f=birds.where((b)=>b['sex']=='Hembra').toList();
    if(m.isEmpty||f.isEmpty){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Registra al menos un macho y una hembra.')));setState(()=>tab=1);return;}
    final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>PairForm(males:m,females:f));
    if(v!=null){data['pairs']=[...pairs,v];await save();}
  }
  Future<void> addChickFromPair(Map<String,dynamic> pair) async {
    final fatherId=pair['maleId']?.toString(), motherId=pair['femaleId']?.toString();
    Map<String,dynamic>? findBird(String? id){
      for(final bird in birds){if(bird['id']==id)return bird;}
      return null;
    }
    final father=findBird(fatherId);
    final mother=findBird(motherId);
    if(father==null||mother==null){
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('No se encontraron los dos padres de esta pareja.')));
      return;
    }
    final v=await showDialog<Map<String,dynamic>>(context:context,builder:(_)=>BirdForm(
      birds:birds, initialSex:'Pichón', initialSireId:fatherId, initialDamId:motherId));
    if(v!=null){data['birds']=[...birds,v];await save();}
  }
  @override Widget build(BuildContext context) {
    if(!ready)return const Scaffold(body:Center(child:CircularProgressIndicator()));
    final loftName=(data['loft']??'TEAM CERRAO').toString();
    final pages=[
      HomePage(loftName:loftName,logoPath:data['logo'],birds:birds,pairs:pairs,captures:captures,reminders:(data['reminders'] as List).map((e)=>Map<String,dynamic>.from(e)).toList(),onAddReminder:addReminder,onNavigate:(target){setState((){if(target==6){birdSection=1;tab=1;}else if(target==1){birdSection=0;tab=1;}else{tab=target;}});}),
      BirdsPage(loftName:loftName,initialSection:birdSection,birds:birds,captures:captures,pairs:pairs,onAdd:addBird,onSave:save,onEdit:editBird,onEditCapture:editCapture,onAddCapture:(id)=>addCapture(forBirdId:id),onAddPair:addPair,onAddChick:addChickFromPair,onDeletePair:(id)async{data['pairs']=pairs.where((p)=>p['id']!=id).toList();await save();}),
      CapturesPage(loftName:loftName,captures:captures,birds:birds,onAdd:addCapture,onEdit:editCapture),
      StatsPage(loftName:loftName,birds:birds,captures:captures),
      HealthPage(loftName:loftName,reminders:(data['reminders'] as List).map((e)=>Map<String,dynamic>.from(e)).toList(),onAdd:addReminder,onEdit:editReminder,onDelete:deleteReminder),
      MorePage(loftName:loftName,data:data,onStats:()=>setState(()=>tab=3),onName:(s)async{data['loft']=s;await save();},onExport:()=>_exportPalomeroBackup(context,data),onImport:importBackup),
    ];
    return Scaffold(
      body:SafeArea(child:IndexedStack(index:tab,children:pages)),
      floatingActionButton:FloatingActionButton(
        heroTag:'palomero_menu_flotante',
        backgroundColor:purple,foregroundColor:Colors.white,elevation:10,
        onPressed:()async{
          final choice=await showModalBottomSheet<int>(context:context,backgroundColor:navy,
            shape:const RoundedRectangleBorder(borderRadius:BorderRadius.vertical(top:Radius.circular(24))),
            builder:(ctx)=>SafeArea(child:Padding(padding:const EdgeInsets.fromLTRB(16,18,16,24),
              child:Column(mainAxisSize:MainAxisSize.min,children:[
                Row(children:[const Expanded(child:Text('MENÚ PRINCIPAL',style:TextStyle(color:Colors.white,fontSize:18,fontWeight:FontWeight.w900))),
                  IconButton(onPressed:()=>Navigator.pop(ctx),icon:const Icon(Icons.close,color:Colors.white))]),
                const SizedBox(height:8),
                _menuTile(ctx,'PALOMAS','Hembras, machos y pichones',Icons.flutter_dash,blue,1),
                _menuTile(ctx,'PAREJAS','Parejas creadas y sus fichas',Icons.favorite,purple,6),
                _menuTile(ctx,'CAPTURAS','Fotografías y vídeos',Icons.camera_alt,cyan,2),
                _menuTile(ctx,'ESTADÍSTICAS','Resumen del palomar',Icons.query_stats,yellow,3),
                _menuTile(ctx,'SALUD','Almanaque y alarmas',Icons.health_and_safety,red,4),
                _menuTile(ctx,'AJUSTES','Copias y configuración',Icons.settings,blue,5),
              ]))));
          if(choice!=null&&mounted){setState((){
            if(choice==0){tab=0;}
            else if(choice==1){birdSection=0;tab=1;}
            else if(choice==6){birdSection=1;tab=1;}
            else{tab=choice;}
          });}
        },
        child:const Icon(Icons.menu,size:30),
      ),
      floatingActionButtonLocation:FloatingActionButtonLocation.endFloat,
    );

  }
}

Widget _menuTile(BuildContext context,String title,String subtitle,IconData icon,Color color,int value)=>Padding(
  padding:const EdgeInsets.only(bottom:8),
  child:Material(color:panel,borderRadius:BorderRadius.circular(15),child:InkWell(
    borderRadius:BorderRadius.circular(15),onTap:()=>Navigator.pop(context,value),
    child:Container(padding:const EdgeInsets.symmetric(horizontal:14,vertical:12),
      decoration:BoxDecoration(borderRadius:BorderRadius.circular(15),border:Border.all(color:color,width:1.2),
        boxShadow:[BoxShadow(color:color.withOpacity(.12),blurRadius:10)]),
      child:Row(children:[Icon(icon,color:color,size:28),const SizedBox(width:13),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(title,style:TextStyle(color:color,fontWeight:FontWeight.w900,fontSize:14)),
          Text(subtitle,style:const TextStyle(color:Colors.white70,fontSize:11))])),
        Icon(Icons.chevron_right,color:color)])))));

class TopHeader extends StatelessWidget {
  final String title, subtitle, loftName;
  const TopHeader({super.key,required this.title,required this.subtitle,this.loftName='TEAM CERRAO'});
  @override Widget build(BuildContext context)=>Container(width:double.infinity,padding:const EdgeInsets.fromLTRB(22,18,22,19),decoration:const BoxDecoration(color:Color(0xFF080808),border:Border(bottom:BorderSide(color:red,width:1.2))),
    child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('PALOMERO QBANO',style:TextStyle(color:Colors.white,fontWeight:FontWeight.w800,fontSize:13,letterSpacing:.4)),
      const SizedBox(height:5),Text(loftName.toUpperCase(),style:const TextStyle(color:Color(0xFFD39BFF),fontSize:15,fontWeight:FontWeight.w900,letterSpacing:1.1)),
      const SizedBox(height:8),Text(title,style:const TextStyle(color:Colors.white,fontSize:25,fontWeight:FontWeight.w800)),
      const SizedBox(height:3),Text(subtitle,style:const TextStyle(color:Color(0xFFE9DFF0),fontSize:12)),
    ]));
}
class HomePage extends StatelessWidget {
  final String loftName;
  final String? logoPath;
  final ValueChanged<int> onNavigate;
  final List<Map<String,dynamic>> birds,pairs,captures,reminders;
  final VoidCallback onAddReminder;
  const HomePage({super.key,required this.loftName,this.logoPath,required this.birds,required this.pairs,required this.captures,required this.reminders,required this.onAddReminder,required this.onNavigate});

  @override
  Widget build(BuildContext context) {
    final hasLogo = logoPath != null && File(logoPath!).existsSync();
    final females=birds.where((b)=>b['sex']=='Hembra').length;
    final males=birds.where((b)=>b['sex']=='Macho').length;
    final chicks=birds.where((b)=>b['sex']=='Pichón'||b['sex']=='Por definir').length;
    Widget stat(String value,String label,Color color,IconData icon)=>Container(
      padding:const EdgeInsets.symmetric(vertical:12,horizontal:5),
      decoration:BoxDecoration(color:panel,border:Border.all(color:color.withOpacity(.75)),borderRadius:BorderRadius.circular(13),
        boxShadow:[BoxShadow(color:color.withOpacity(.12),blurRadius:12)]),
      child:Column(children:[Icon(icon,color:color,size:24),const SizedBox(height:5),
        Text(value,style:TextStyle(color:color,fontSize:23,fontWeight:FontWeight.w900)),
        Text(label,textAlign:TextAlign.center,style:const TextStyle(color:Colors.white,fontSize:10,fontWeight:FontWeight.w700))]));
    return Container(
      color:bg,width:double.infinity,height:double.infinity,
      child:ListView(padding:const EdgeInsets.fromLTRB(16,16,16,24),children:[
        Container(padding:const EdgeInsets.all(12),decoration:BoxDecoration(
          color:navy,borderRadius:BorderRadius.circular(22),border:Border.all(color:blue,width:1.5),
          boxShadow:[BoxShadow(color:blue.withOpacity(.22),blurRadius:22)]),
          child:Column(children:[
            const Icon(Icons.workspace_premium,color:yellow,size:34),
            const Text('PALOMERO QBANO',textAlign:TextAlign.center,style:TextStyle(color:Colors.white,fontSize:25,fontWeight:FontWeight.w900,letterSpacing:1.1)),
            Text(loftName.toUpperCase(),style:const TextStyle(color:yellow,fontSize:13,fontWeight:FontWeight.w800,letterSpacing:1)),
            const SizedBox(height:12),
            ClipRRect(borderRadius:BorderRadius.circular(16),child:Container(
              height:hasLogo?205:180,width:double.infinity,color:panel,
              child:hasLogo?Image.file(File(logoPath!),fit:BoxFit.contain,
                errorBuilder:(_,__,___)=>const Icon(Icons.flutter_dash,color:blue,size:105))
                :const Icon(Icons.flutter_dash,color:blue,size:110))),
          ])),
        const SizedBox(height:16),
        Container(padding:const EdgeInsets.all(12),decoration:BoxDecoration(
          color:navy,borderRadius:BorderRadius.circular(18),border:Border.all(color:blue,width:1.4),
          boxShadow:[BoxShadow(color:blue.withOpacity(.16),blurRadius:18)]),
          child:Column(children:[
            const Row(mainAxisAlignment:MainAxisAlignment.center,children:[
              Icon(Icons.query_stats,color:cyan),SizedBox(width:8),
              Text('ESTADÍSTICAS DEL PALOMAR',style:TextStyle(color:Colors.white,fontWeight:FontWeight.w900,fontSize:15,letterSpacing:.4))]),
            const SizedBox(height:12),
            GridView.count(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisCount:3,
              childAspectRatio:1.18,crossAxisSpacing:7,mainAxisSpacing:7,children:[
              stat('${birds.length}','Palomas',Colors.white,Icons.flutter_dash),
              stat('$females','Hembras',red,Icons.female),
              stat('$males','Machos',blue,Icons.male),
              stat('$chicks','Pichones',yellow,Icons.child_care),
              stat('${pairs.length}','Parejas',purple,Icons.favorite),
              stat('${captures.length}','Capturas',cyan,Icons.emoji_events),
            ]),
          ])),
        const SizedBox(height:18),
        Center(
          child: SizedBox(
            width: 230,
            height: 58,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [yellow, Color(0xFFFFA900)]),
                borderRadius: BorderRadius.circular(30),
                boxShadow: [BoxShadow(color: yellow.withOpacity(.28), blurRadius: 18)],
              ),
              child: TextButton.icon(
                onPressed: () => onNavigate(0),
                icon: const Icon(Icons.home, color: Colors.black, size: 27),
                label: const Text(
                  'INICIO',
                  style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900, fontSize: 22),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height:8),
        const Center(child:Text('Abre el menú flotante para acceder a todas las secciones',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:11))),
      ]),
    );
  }
}

class BirdsPage extends StatefulWidget {
  final String loftName;
  final int initialSection;
  final List<Map<String,dynamic>> birds,captures,pairs;
  final VoidCallback onAdd,onSave,onAddPair;
  final ValueChanged<String> onAddCapture,onDeletePair;
  final Future<void> Function(Map<String,dynamic>) onAddChick;
  final Future<bool> Function(Map<String,dynamic>) onEdit,onEditCapture;
  const BirdsPage({super.key,this.loftName='TEAM CERRAO',this.initialSection=0,required this.birds,required this.captures,required this.pairs,required this.onAdd,required this.onSave,required this.onEdit,required this.onEditCapture,required this.onAddCapture,required this.onAddPair,required this.onAddChick,required this.onDeletePair});
  @override State<BirdsPage> createState()=>_BirdsPageState();
}
class _BirdsPageState extends State<BirdsPage>{
  String query='';
  int section=0;
  @override void initState(){super.initState();section=widget.initialSection;}
  @override void didUpdateWidget(covariant BirdsPage oldWidget){super.didUpdateWidget(oldWidget);if(oldWidget.initialSection!=widget.initialSection)section=widget.initialSection;}
  Widget _sectionButton(String label,IconData icon,int index){
    final selected=section==index;
    return Expanded(child:Padding(padding:const EdgeInsets.symmetric(horizontal:4),child:FilledButton.tonalIcon(
      onPressed:()=>setState(()=>section=index),icon:Icon(icon,size:18),
      label:Text(label,style:const TextStyle(fontSize:11,fontWeight:FontWeight.w800)),
      style:FilledButton.styleFrom(backgroundColor:selected?blue.withOpacity(.25):panel,foregroundColor:selected?const Color(0xFFE2BEFF):Colors.white,side:BorderSide(color:selected?blue:line),padding:const EdgeInsets.symmetric(vertical:13)),
    )));
  }
  Widget _categoryButton(BuildContext context,String label,String sex,Color color,IconData icon) {
    final count=widget.birds.where((b)=>sex=='Pichón'?(b['sex']=='Pichón'||b['sex']=='Por definir'):b['sex']==sex).length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>BirdCategoryPage(loftName:widget.loftName,title:label,sex:sex,birds:widget.birds,captures:widget.captures,onSave:widget.onSave,onEdit:widget.onEdit,onEditCapture:widget.onEditCapture,onAddCapture:widget.onAddCapture))),
          child: Ink(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: const Color(0xFF101010),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: color, width: 1.5),
            ),
            child: Row(children: [
              Container(width:58,height:58,decoration:BoxDecoration(color:color.withOpacity(.20),shape:BoxShape.circle,border:Border.all(color:color,width:1.5)),
                child:Stack(alignment:Alignment.center,children:[const Icon(Icons.flutter_dash,color:Colors.white,size:34),Positioned(right:1,bottom:0,child:Icon(icon,color:color,size:23))])),
              const SizedBox(width:15),
              Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(label,style:TextStyle(color:color,fontSize:17,fontWeight:FontWeight.w900,letterSpacing:.8)),
                const SizedBox(height:4),
                Text('$count ejemplares registrados',style:const TextStyle(color:Color(0xFFE9DFF0),fontSize:11,fontWeight:FontWeight.w600)),
              ])),
              Icon(Icons.arrow_forward_ios_rounded,color:color,size:23),
            ]),
          ),
        ),
      ),
    );
  }
  @override Widget build(BuildContext context){
    final filtered=widget.birds.where((b)=>('${b['name']} ${b['ring']}').toLowerCase().contains(query.toLowerCase())).toList();
    final females=filtered.where((b)=>b['sex']=='Hembra').toList(),males=filtered.where((b)=>b['sex']=='Macho').toList(),chicks=filtered.where((b)=>b['sex']=='Pichón'||b['sex']=='Por definir').toList();
    Widget card(Map<String,dynamic> b)=>_BirdCard(bird:b,birds:widget.birds,captures:widget.captures,onSave:widget.onSave,onEdit:widget.onEdit,onEditCapture:widget.onEditCapture,onAddCapture:widget.onAddCapture);
    return Column(children:[
      TopHeader(loftName:widget.loftName,title:'Palomas',subtitle:'Ejemplares, reproducción y pedigrí'),
      Padding(padding:const EdgeInsets.fromLTRB(14,12,14,8),child:Row(children:[
        _sectionButton('EJEMPLARES',Icons.flutter_dash,0),
        _sectionButton('PAREJAS',Icons.favorite,1),
      ])),
      Expanded(child:section==0?ListView(padding:const EdgeInsets.fromLTRB(18,10,18,24),children:[
        TextField(onChanged:(v)=>setState(()=>query=v),decoration:const InputDecoration(prefixIcon:Icon(Icons.search),hintText:'Buscar por nombre o anillo')),
        const SizedBox(height:18),
        const _Label('CATEGORÍAS DE EJEMPLARES',null,Colors.white),
        const SizedBox(height:12),
        _categoryButton(context,'HEMBRAS','Hembra',red,Icons.female),
        _categoryButton(context,'MACHOS','Macho',blue,Icons.male),
        _categoryButton(context,'PICHONES','Pichón',Colors.white,Icons.child_care),
        const SizedBox(height:6),
        SizedBox(width:double.infinity,child:FilledButton.icon(onPressed:widget.onAdd,icon:const Icon(Icons.add),label:const Text('AGREGAR PALOMA'),style:FilledButton.styleFrom(backgroundColor:red,padding:const EdgeInsets.all(15)))),
      ]):PairsPage(pairs:widget.pairs,birds:widget.birds,captures:widget.captures,onSave:widget.onSave,onEdit:widget.onEdit,onEditCapture:widget.onEditCapture,onAddCapture:widget.onAddCapture,onAdd:widget.onAddPair,onAddChick:widget.onAddChick,onDelete:widget.onDeletePair))
    ]);
  }
}
class _BirdCard extends StatelessWidget {
  final Map<String,dynamic> bird;
  final List<Map<String,dynamic>> birds,captures;
  final VoidCallback onSave;
  final ValueChanged<String> onAddCapture;
  final Future<bool> Function(Map<String,dynamic>) onEdit,onEditCapture;
  const _BirdCard({required this.bird,required this.birds,required this.captures,required this.onSave,required this.onEdit,required this.onEditCapture,required this.onAddCapture});
  @override Widget build(BuildContext context)=>Card(elevation:0,color:panel,margin:const EdgeInsets.only(top:10),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16),side:const BorderSide(color:Color(0xFF254A82))),
    child:ListTile(onTap:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>BirdDetail(bird:bird,birds:birds,captures:captures,onSave:onSave,onEdit:onEdit,onEditCapture:onEditCapture,onAddCapture:onAddCapture))),leading:Photo(path:bird['photo'],size:72),title:Text('${bird['name']}',style:const TextStyle(color:Colors.white,fontWeight:FontWeight.w900)),subtitle:Text('Anillo: ${bird['ring']}  •  ${bird['sex']}',style:const TextStyle(color:muted,fontSize:12)),trailing:const Icon(Icons.chevron_right,color:blue)));
}
class BirdDetail extends StatelessWidget {
  final Map<String,dynamic> bird;
  final List<Map<String,dynamic>> birds,captures;
  final VoidCallback onSave;
  final ValueChanged<String> onAddCapture;
  final Future<bool> Function(Map<String,dynamic>) onEdit,onEditCapture;
  const BirdDetail({super.key,required this.bird,required this.birds,required this.captures,required this.onSave,required this.onEdit,required this.onEditCapture,required this.onAddCapture});
  @override Widget build(BuildContext context){
    final own=captures.where((c)=>c['birdId']==bird['id']).toList();
    final birdPhotos=((bird['photos'] as List?)??[]).map((e)=>e.toString()).where((p)=>p.isNotEmpty).toList();
    if(birdPhotos.isEmpty && (bird['photo']??'').toString().isNotEmpty) birdPhotos.add(bird['photo'].toString());
    void openGallery(int index)=>Navigator.push(context,MaterialPageRoute(builder:(_)=>BirdPhotoGallery(name:bird['name'].toString(),paths:birdPhotos,initialIndex:index)));
    Map<String,dynamic>? byId(dynamic id){for(final b in birds){if(b['id']==id)return b;}return null;}
    final father=byId(bird['sireId']),mother=byId(bird['damId']);
    final children=birds.where((b)=>b['sireId']==bird['id']||b['damId']==bird['id']).toList();
    return Scaffold(backgroundColor:bg,body:Column(children:[
      const TopHeader(title:'Ficha del ejemplar',subtitle:'Información individual y actividad'),
      Expanded(child:ListView(padding:const EdgeInsets.all(18),children:[
        Container(padding:const EdgeInsets.all(14),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(18),border:Border.all(color:const Color(0xFFE8DDEA))),child:Row(children:[
          GestureDetector(onTap:birdPhotos.isEmpty?null:()=>openGallery(0),child:Photo(path:bird['photo'],size:112)),const SizedBox(width:15),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text('${bird['name']}',style:const TextStyle(color:Colors.white,fontWeight:FontWeight.w900,fontSize:21)),Text('Anillo: ${bird['ring']}',style:const TextStyle(color:muted,fontSize:12)),Text('${bird['sex']} · Activo',style:const TextStyle(color:blue,fontWeight:FontWeight.w700,fontSize:12)),
            const SizedBox(height:12),FilledButton(onPressed:()async{final changed=await onEdit(bird);if(changed&&context.mounted)Navigator.pop(context);},style:FilledButton.styleFrom(backgroundColor:blue),child:const Text('EDITAR FICHA',style:TextStyle(fontSize:11,fontWeight:FontWeight.bold)))
          ]))
        ])),
        if(birdPhotos.isNotEmpty) ...[
          const SizedBox(height:12),
          SizedBox(height:76,child:ListView.separated(scrollDirection:Axis.horizontal,itemCount:birdPhotos.length,separatorBuilder:(_,__)=>const SizedBox(width:9),itemBuilder:(context,index)=>GestureDetector(onTap:()=>openGallery(index),child:Photo(path:birdPhotos[index],size:72)))),
          const SizedBox(height:5),const Text('Toca una foto para ampliarla · Desliza para ver las demás',style:TextStyle(color:Colors.white70,fontSize:11)),
        ],
        const SizedBox(height:22),const _Label('PEDIGRÍ',null,Colors.white),
        _GenealogyTree(father:father,mother:mother,children:children),
        const SizedBox(height:22),const _Label('DATOS DEL EJEMPLAR',null,Colors.white),
        _InfoBox(rows:{'Fecha de nacimiento':bird['birth']??'—','Color / raza':bird['color']??'—'}),
        const SizedBox(height:22),_Label('CAPTURAS REALIZADAS',own.length,Colors.white),
        if(own.isEmpty)const _Empty('Este ejemplar todavía no tiene capturas registradas.'),
        ...own.map((c)=>_CaptureCard(capture:c,performer:bird['name'].toString(),onEdit:onEditCapture)),
        const SizedBox(height:12),FilledButton.icon(onPressed:()=>onAddCapture(bird['id'].toString()),style:FilledButton.styleFrom(backgroundColor:red,padding:const EdgeInsets.all(15)),icon:const Icon(Icons.add_a_photo),label:const Text('AÑADIR CAPTURA DE ESTE EJEMPLAR'))
      ]))
    ]));
  }
}

class PairsPage extends StatelessWidget {
  final List<Map<String,dynamic>> pairs,birds,captures;
  final VoidCallback onAdd,onSave;
  final ValueChanged<String> onDelete,onAddCapture;
  final Future<bool> Function(Map<String,dynamic>) onEdit,onEditCapture;
  final Future<void> Function(Map<String,dynamic>) onAddChick;
  const PairsPage({super.key,required this.pairs,required this.birds,required this.captures,required this.onAdd,required this.onSave,required this.onEdit,required this.onEditCapture,required this.onAddCapture,required this.onAddChick,required this.onDelete});
  Map<String,dynamic>? find(String? id){for(final b in birds){if(b['id']==id)return b;}return null;}
  @override Widget build(BuildContext context)=>ListView(padding:const EdgeInsets.fromLTRB(18,8,18,24),children:[
      SizedBox(width:double.infinity,child:FilledButton.icon(onPressed:onAdd,icon:const Icon(Icons.add),label:const Text('CREAR NUEVA PAREJA'),style:FilledButton.styleFrom(backgroundColor:red,padding:const EdgeInsets.all(15)))),
      const SizedBox(height:24),const _Label('PAREJAS REGISTRADAS',null,Colors.white),
      if(pairs.isEmpty)const _Empty('Todavía no hay parejas registradas.'),
      ...pairs.map((p){final m=find(p['maleId']),f=find(p['femaleId']);return Card(elevation:0,color:Colors.white,margin:const EdgeInsets.only(top:12),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(17),side:const BorderSide(color:Color(0xFFDCE4EB))),child:Padding(padding:const EdgeInsets.all(14),child:Column(children:[
        Row(children:[
          Expanded(child:Row(children:[Photo(path:m == null ? null : m['photo'],size:64),const SizedBox(width:8),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('MACHO',style:TextStyle(color:blue,fontSize:10,fontWeight:FontWeight.w900)),Text((m == null ? '—' : m['name'] ?? '—').toString(),style:const TextStyle(color:navy,fontWeight:FontWeight.bold)),Text('Anillo: ${m == null ? '—' : m['ring'] ?? '—'}',style:const TextStyle(color:muted,fontSize:11))]))])),
          const Icon(Icons.favorite,color:blue,size:27),
          Expanded(child:Row(children:[const SizedBox(width:8),Photo(path:f == null ? null : f['photo'],size:64),const SizedBox(width:8),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('HEMBRA',style:TextStyle(color:red,fontSize:10,fontWeight:FontWeight.w900)),Text((f == null ? '—' : f['name'] ?? '—').toString(),style:const TextStyle(color:navy,fontWeight:FontWeight.bold)),Text('Anillo: ${f == null ? '—' : f['ring'] ?? '—'}',style:const TextStyle(color:muted,fontSize:11))]))]))
        ]),
        if(m!=null) ExpansionTile(
          tilePadding:EdgeInsets.zero,
          leading:const Icon(Icons.account_tree,color:blue),
          title:const Text('PEDIGRÍ DEL MACHO',style:TextStyle(color:navy,fontWeight:FontWeight.w900,fontSize:11)),
          children:[_GenealogyTree(father:find(m['sireId']),mother:find(m['damId']),children:birds.where((b)=>b['sireId']==m['id']||b['damId']==m['id']).toList())],
        ),
        if(f!=null) ExpansionTile(
          tilePadding:EdgeInsets.zero,
          leading:const Icon(Icons.account_tree,color:red),
          title:const Text('PEDIGRÍ DE LA HEMBRA',style:TextStyle(color:navy,fontWeight:FontWeight.w900,fontSize:11)),
          children:[_GenealogyTree(father:find(f['sireId']),mother:find(f['damId']),children:birds.where((b)=>b['sireId']==f['id']||b['damId']==f['id']).toList())],
        ),
        const SizedBox(height:8),
        SizedBox(width:double.infinity,child:FilledButton.icon(
          onPressed:m==null||f==null?null:()=>onAddChick(p),
          icon:const Icon(Icons.child_care),
          label:const Text('ASIGNAR PICHÓN DE ESTA PAREJA'),
          style:FilledButton.styleFrom(backgroundColor:blue,padding:const EdgeInsets.all(13)),
        )),
        Align(alignment:Alignment.centerRight,child:TextButton(onPressed:()=>onDelete(p['id']),child:const Text('ELIMINAR',style:TextStyle(color:red))))
      ])));})
  ]);
}

class BirdCategoryPage extends StatelessWidget {
  final String title,sex,loftName;
  final List<Map<String,dynamic>> birds,captures;
  final VoidCallback onSave;
  final ValueChanged<String> onAddCapture;
  final Future<bool> Function(Map<String,dynamic>) onEdit,onEditCapture;
  const BirdCategoryPage({super.key,this.loftName='TEAM CERRAO',required this.title,required this.sex,required this.birds,required this.captures,required this.onSave,required this.onEdit,required this.onEditCapture,required this.onAddCapture});
  @override Widget build(BuildContext context) {
    final selected=birds.where((b)=>sex=='Pichón'?(b['sex']=='Pichón'||b['sex']=='Por definir'):b['sex']==sex).toList()
      ..sort((a,b)=>(a['name']??'').toString().toLowerCase().compareTo((b['name']??'').toString().toLowerCase()));
    final color=sex=='Hembra'?red:sex=='Macho'?blue:yellow;
    return Scaffold(backgroundColor:bg,body:Column(children:[
      TopHeader(loftName:loftName,title:title,subtitle:'Ejemplares registrados en esta categoría'),
      Expanded(child:ListView(padding:const EdgeInsets.fromLTRB(18,10,18,24),children:[
        _Label(title,selected.length,color),
        if(selected.isEmpty)_Empty('Todavía no hay ejemplares en esta categoría.'),
        ...selected.map((bird)=>_BirdCard(bird:bird,birds:birds,captures:captures,onSave:onSave,onEdit:onEdit,onEditCapture:onEditCapture,onAddCapture:onAddCapture))
      ]))
    ]));
  }
}

class CapturesPage extends StatelessWidget {
  final String loftName;
  final List<Map<String,dynamic>> captures,birds;final VoidCallback onAdd;final Future<bool> Function(Map<String,dynamic>) onEdit;
  const CapturesPage({super.key,this.loftName='TEAM CERRAO',required this.captures,required this.birds,required this.onAdd,required this.onEdit});
  String name(String? id){for(final b in birds){if(b['id']==id)return b['name']??'—';}return '—';}
  @override Widget build(BuildContext context){
    final y=DateTime.now().year.toString();final count=captures.where((c)=>(c['date']??'').toString().startsWith(y)).length;
    final ordered=[...captures]..sort((a,b)=>(b['date']??'').toString().compareTo((a['date']??'').toString()));
    return Column(children:[TopHeader(loftName:loftName,title:'Capturas',subtitle:'Registro fotográfico vinculado al ejemplar'),
      Expanded(child:ListView(padding:const EdgeInsets.all(18),children:[
        Container(padding:const EdgeInsets.all(18),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(17),border:Border.all(color:const Color(0xFFE8DDEA))),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          const Text('CAPTURAS DEL AÑO',style:TextStyle(color:Colors.white,fontWeight:FontWeight.w900)),const SizedBox(height:5),const Text('RESUMEN ANUAL',style:TextStyle(color:muted,fontSize:12)),Text('$count',style:const TextStyle(color:blue,fontSize:30,fontWeight:FontWeight.w900))
        ])),
        const SizedBox(height:22),_Label('REGISTROS',captures.length,Colors.white),
        if(ordered.isEmpty)const _Empty('Todavía no hay capturas registradas.'),
        ...ordered.map((c)=>_CaptureCard(capture:c,performer:name(c['birdId']),onEdit:onEdit)),
        const SizedBox(height:14),SizedBox(width:double.infinity,child:FilledButton.icon(onPressed:onAdd,icon:const Icon(Icons.add),label:const Text('AÑADIR CAPTURA'),style:FilledButton.styleFrom(backgroundColor:red,padding:const EdgeInsets.all(15))))
      ]))
    ]);
  }
}
class _CaptureCard extends StatelessWidget {
  final Map<String,dynamic> capture;final String performer;final Future<bool> Function(Map<String,dynamic>) onEdit;
  const _CaptureCard({required this.capture,required this.performer,required this.onEdit});
  @override Widget build(BuildContext context)=>Card(elevation:0,color:Colors.white,margin:const EdgeInsets.only(top:10),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16),side:const BorderSide(color:Color(0xFFDCE4EB))),child:Padding(padding:const EdgeInsets.all(12),child:Row(children:[
    Photo(path:capture['photo'],size:82),const SizedBox(width:13),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('Captura registrada',style:TextStyle(color:navy,fontWeight:FontWeight.w900)),const SizedBox(height:5),
      Text('Anillo capturado: ${capture['ring']}',style:const TextStyle(color:muted,fontSize:12)),Text('Fecha: ${capture['date']}',style:const TextStyle(color:muted,fontSize:12)),Text('Realizada por: $performer',style:const TextStyle(color:blue,fontSize:12,fontWeight:FontWeight.bold)),
      const SizedBox(height:4),Wrap(spacing:2,children:[if((capture['video']??'').toString().isNotEmpty)TextButton.icon(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>VideoScreen(path:capture['video']))),icon:const Icon(Icons.play_circle_outline,size:18),label:const Text('VER VÍDEO')),TextButton.icon(onPressed:()async{await onEdit(capture);},icon:const Icon(Icons.edit_outlined,size:18),label:const Text('EDITAR'))])
    ]))
  ])));
}

class StatsPage extends StatelessWidget {
  final String loftName;
  final List<Map<String,dynamic>> birds,captures;
  const StatsPage({super.key,this.loftName='TEAM CERRAO',required this.birds,required this.captures});
  @override Widget build(BuildContext context){
    final y=DateTime.now().year.toString();final annual=captures.where((c)=>(c['date']??'').toString().startsWith(y)).length;
    final males=birds.where((b)=>b['sex']=='Macho').length,females=birds.where((b)=>b['sex']=='Hembra').length;
    return Scaffold(backgroundColor:bg,body:Column(children:[
      TopHeader(loftName:loftName,title:'Estadísticas',subtitle:'Consulta la evolución de tu palomar'),
      Expanded(child:ListView(padding:const EdgeInsets.all(18),children:[
        const Text('RESUMEN ANUAL',style:TextStyle(color:Colors.white,fontWeight:FontWeight.w900)),
        const SizedBox(height:14),GridView.count(crossAxisCount:2,shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),crossAxisSpacing:12,mainAxisSpacing:12,childAspectRatio:1.55,children:[
          _StatBox('Palomas','${birds.length}',blue),_StatBox('Machos','$males',navy),_StatBox('Hembras','$females',red),_StatBox('Capturas','$annual',blue)
        ]),
        const SizedBox(height:30),const Text('ACTIVIDAD DE CAPTURAS',style:TextStyle(color:Colors.white,fontWeight:FontWeight.w900)),
        const SizedBox(height:14),Container(height:210,width:double.infinity,alignment:Alignment.center,padding:const EdgeInsets.all(18),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(17),border:Border.all(color:const Color(0xFFE8DDEA))),child:Text(captures.isEmpty?'Las estadísticas se actualizarán cuando registres tus ejemplares y capturas.':'Tienes $annual capturas registradas este año.',textAlign:TextAlign.center,style:const TextStyle(color:muted,height:1.8)))
      ]))
    ]));
  }
}
class _StatBox extends StatelessWidget {
  final String title,value;final Color color;const _StatBox(this.title,this.value,this.color);
  @override Widget build(BuildContext context)=>Container(padding:const EdgeInsets.all(14),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(17),border:Border.all(color:const Color(0xFFE8DDEA))),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(title,style:const TextStyle(color:muted,fontSize:11)),const Spacer(),Text(value,style:TextStyle(color:color,fontSize:27,fontWeight:FontWeight.w900))]));
}

class MorePage extends StatelessWidget {
  final String loftName;
  final Map<String,dynamic> data;final VoidCallback onStats;final ValueChanged<String> onName;final VoidCallback onExport;final VoidCallback onImport;
  const MorePage({super.key,this.loftName='TEAM CERRAO',required this.data,required this.onStats,required this.onName,required this.onExport,required this.onImport});
  @override Widget build(BuildContext context)=>Column(children:[
    TopHeader(loftName:loftName,title:'Configuración',subtitle:'Personaliza la información de tu palomar'),
    Expanded(child:ListView(padding:const EdgeInsets.all(18),children:[
      _SettingTile(icon:Icons.image_outlined,title:'Cambiar logo del palomar',onTap:()async{final x=await ImagePicker().pickImage(source:ImageSource.gallery,imageQuality:90);if(x!=null){final saved=await _persistMedia(x,'loft_logo');if(saved!=null){data['logo']=saved;onName(data['loft']??'TEAM CERRAO');}}}),
      _SettingTile(icon:Icons.save_outlined,title:'Copias de seguridad',onTap:()=>_info(context,'Los datos se guardan automáticamente en este dispositivo.')),
      _SettingTile(icon:Icons.folder_zip_outlined,title:'Exportar todo (fotos, vídeos y datos)',onTap:onExport),
      _SettingTile(icon:Icons.restore_page_outlined,title:'Importar copia ZIP (restaurar datos, fotos y vídeos)',onTap:onImport),
      _SettingTile(icon:Icons.settings,title:'Preferencias de la aplicación',onTap:()=>_info(context,'Preferencias de PALOMERO QBANO.')),
      _SettingTile(icon:Icons.info_outline,title:'Acerca de PALOMERO QBANO',onTap:()=>showAboutDialog(context:context,applicationName:'PALOMERO QBANO',applicationVersion:'1.0.0',children:const[Text('Tu palomar, organizado.')])),
      const SizedBox(height:12),ListTile(leading:const Icon(Icons.bar_chart,color:blue),title:const Text('Estadísticas',style:TextStyle(color:navy,fontWeight:FontWeight.bold)),trailing:const Icon(Icons.chevron_right),onTap:onStats)
    ]))
  ]);
}
void _info(BuildContext context,String s)=>showDialog(context:context,builder:(ctx)=>AlertDialog(content:Text(s),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('ACEPTAR'))]));
class _SettingTile extends StatelessWidget {
  final IconData icon;final String title;final VoidCallback onTap;const _SettingTile({required this.icon,required this.title,required this.onTap});
  @override Widget build(BuildContext context)=>Card(elevation:0,color:Colors.white,margin:const EdgeInsets.only(bottom:17),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(17),side:const BorderSide(color:Color(0xFFDCE4EB))),child:ListTile(onTap:onTap,contentPadding:const EdgeInsets.symmetric(horizontal:16,vertical:12),leading:Icon(icon,color:blue),title:Text(title,style:const TextStyle(color:Colors.white,fontWeight:FontWeight.w800,fontSize:13)),trailing:const Icon(Icons.chevron_right,color:muted)));
}

class BirdForm extends StatefulWidget {
  final Map<String,dynamic>? initialBird;
  final List<Map<String,dynamic>> birds;
  final String? initialSex,initialSireId,initialDamId;
  const BirdForm({super.key,this.initialBird,this.birds=const [],this.initialSex,this.initialSireId,this.initialDamId});
  @override State<BirdForm> createState()=>_BirdFormState();
}
class _BirdFormState extends State<BirdForm>{
  late final TextEditingController name,ring,birth,color;late String sex;String? photo,sireId,damId;List<String> photos=[];bool isPickingPhoto=false;
  @override void dispose(){name.dispose();ring.dispose();birth.dispose();color.dispose();super.dispose();}
  @override void initState(){super.initState();final b=widget.initialBird;name=TextEditingController(text:b == null ? '' : b['name']?.toString() ?? '');ring=TextEditingController(text:b == null ? '' : b['ring']?.toString() ?? '');birth=TextEditingController(text:b == null ? '' : b['birth']?.toString() ?? '');color=TextEditingController(text:b == null ? '' : b['color']?.toString() ?? '');sex=b == null ? (widget.initialSex ?? 'Macho') : b['sex']?.toString() ?? 'Macho';photo=b == null ? null : b['photo']?.toString();photos=b == null ? [] : ((b['photos'] as List?)??[]).map((e)=>e.toString()).where((p)=>p.isNotEmpty).toList();if(photos.isEmpty&&photo!=null&&photo!.isNotEmpty)photos.add(photo!);sireId=b == null ? widget.initialSireId : b['sireId']?.toString();damId=b == null ? widget.initialDamId : b['damId']?.toString();}
  Future<void> takePhoto() async {
    if (isPickingPhoto) return;
    setState(() => isPickingPhoto = true);
    try {
      final xs = await ImagePicker().pickMultiImage(maxWidth: 1920, maxHeight: 1920, imageQuality: 85);
      if (!mounted || xs.isEmpty) return;
      final saved = <String>[];
      for (final x in xs) {
        try {
          final path = await _persistMedia(x, 'bird_photos');
          if (path != null) saved.add(path);
        } catch (e) {
          debugPrint('No se pudo guardar una foto del ejemplar: $e');
        }
      }
      if (!mounted) return;
      if (saved.isNotEmpty) {
        setState(() { photos.addAll(saved); photo ??= saved.first; });
      } else {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No se pudo guardar la foto. Intenta seleccionar una imagen más pequeña.')));
      }
    } catch (e, stack) {
      debugPrint('Error al seleccionar fotos del ejemplar: $e\\n$stack');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se pudo cargar la foto: $e')));
    } finally {
      if (mounted) setState(() => isPickingPhoto = false);
    }
  }
  @override Widget build(BuildContext context)=>AlertDialog(title:Text(widget.initialBird==null?'Agregar paloma':'Editar ficha de paloma'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
    GestureDetector(onTap:isPickingPhoto?null:takePhoto,child:Column(children:[if(isPickingPhoto)const SizedBox(width:90,height:90,child:Center(child:CircularProgressIndicator()))else Photo(path:photo,size:90),const SizedBox(height:5),Text(isPickingPhoto?'CARGANDO FOTOS...':photos.isEmpty?'AÑADIR FOTOS':'AÑADIR MÁS FOTOS (${photos.length})',style:const TextStyle(color:blue,fontWeight:FontWeight.bold,fontSize:10))])),
    if (photos.isNotEmpty)
      SizedBox(
        height: 66,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: photos.length,
          separatorBuilder: (_, __) => const SizedBox(width: 7),
          itemBuilder: (context, index) {
            return Stack(
              children: [
                Photo(path: photos[index], size: 58),
                Positioned(
                  right: 0,
                  top: 0,
                  child: GestureDetector(
                    onTap: () {
                      setState(() {
                        final removed = photos.removeAt(index);
                        if (photo == removed) {
                          photo = photos.isEmpty ? null : photos.first;
                        }
                      });
                    },
                    child: Container(
                      decoration: const BoxDecoration(
                        color: red,
                        shape: BoxShape.circle,
                      ),
                      padding: const EdgeInsets.all(3),
                      child: const Icon(Icons.close, color: Colors.white, size: 13),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    const SizedBox(height:10),
    TextField(controller:name,decoration:const InputDecoration(labelText:'Nombre del ejemplar')),const SizedBox(height:8),
    TextField(controller:ring,decoration:const InputDecoration(labelText:'Anillo (opcional)',hintText:'Puedes dejarlo vacío')),const SizedBox(height:8),
    DropdownButtonFormField(value:sex,decoration:const InputDecoration(labelText:'Categoría'),items:const[DropdownMenuItem(value:'Macho',child:Text('Macho')),DropdownMenuItem(value:'Hembra',child:Text('Hembra')),DropdownMenuItem(value:'Pichón',child:Text('Pichón'))],onChanged:(v)=>setState(()=>sex=v??'Macho')),
    const SizedBox(height:8),TextField(controller:birth,decoration:const InputDecoration(labelText:'Fecha de nacimiento')),const SizedBox(height:8),TextField(controller:color,decoration:const InputDecoration(labelText:'Color / raza')),
    const SizedBox(height:12),const Align(alignment:Alignment.centerLeft,child:Text('PADRES · PEDIGRÍ',style:TextStyle(color:navy,fontWeight:FontWeight.w900,fontSize:11))),
    const SizedBox(height:8),DropdownButtonFormField<String?>(value:sireId,decoration:const InputDecoration(labelText:'Padre (macho)'),items:[const DropdownMenuItem<String?>(value:null,child:Text('Sin asignar')), ...widget.birds.where((x)=>x['sex']=='Macho'&&x['id']!=(widget.initialBird == null ? null : widget.initialBird!['id'])).map((x)=>DropdownMenuItem<String?>(value:x['id'] as String,child:Text('${x['name']} · ${x['ring']}')))],onChanged:(v)=>setState(()=>sireId=v)),
    const SizedBox(height:8),DropdownButtonFormField<String?>(value:damId,decoration:const InputDecoration(labelText:'Madre (hembra)'),items:[const DropdownMenuItem<String?>(value:null,child:Text('Sin asignar')), ...widget.birds.where((x)=>x['sex']=='Hembra'&&x['id']!=(widget.initialBird == null ? null : widget.initialBird!['id'])).map((x)=>DropdownMenuItem<String?>(value:x['id'] as String,child:Text('${x['name']} · ${x['ring']}')))],onChanged:(v)=>setState(()=>damId=v))
  ])),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('CANCELAR')),FilledButton(onPressed:(){if(name.text.trim().isEmpty)return;Navigator.pop(context,{...?widget.initialBird,'id':(widget.initialBird == null ? DateTime.now().microsecondsSinceEpoch.toString() : widget.initialBird!['id']),'name':name.text.trim(),'ring':ring.text.trim(),'sex':sex,'birth':birth.text,'color':color.text,'photo':photo,'photos':photos,'sireId':sireId,'damId':damId});},child:Text(widget.initialBird==null?'GUARDAR':'GUARDAR CAMBIOS'))]);
}
class CaptureForm extends StatefulWidget {final List<Map<String,dynamic>> birds;final Map<String,dynamic>? initialCapture;final String? initialBirdId;const CaptureForm({super.key,required this.birds,this.initialCapture,this.initialBirdId});@override State<CaptureForm> createState()=>_CaptureFormState();}
class _CaptureFormState extends State<CaptureForm>{
  late final TextEditingController ring,date;String? birdId,photo,video;
  @override void initState(){super.initState();final c=widget.initialCapture;ring=TextEditingController(text:c == null ? '' : c['ring']?.toString() ?? '');date=TextEditingController(text:c == null ? DateTime.now().toIso8601String().substring(0,10) : c['date']?.toString() ?? DateTime.now().toIso8601String().substring(0,10));birdId=c == null ? (widget.initialBirdId ?? widget.birds.first['id']) : c['birdId']?.toString() ?? widget.birds.first['id'];photo=c == null ? null : c['photo']?.toString();video=c == null ? null : c['video']?.toString();}
  @override void dispose(){ring.dispose();date.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>AlertDialog(title:Text(widget.initialCapture==null?'Añadir captura':'Editar captura'),content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
    GestureDetector(onTap:()async{final x=await ImagePicker().pickImage(source:ImageSource.gallery,imageQuality:85);if(x!=null){final saved=await _persistMedia(x,'capture_photos');if(saved!=null)setState(()=>photo=saved);}},child:Container(height:140,width:double.infinity,decoration:BoxDecoration(color:bg,borderRadius:BorderRadius.circular(14)),child:photo==null?const Icon(Icons.add_a_photo,color:blue,size:35):ClipRRect(borderRadius:BorderRadius.circular(14),child:Image.file(File(photo!),fit:BoxFit.cover)))),
    const SizedBox(height:10),TextField(controller:ring,decoration:const InputDecoration(labelText:'Anillo de la paloma capturada')),const SizedBox(height:8),
    DropdownButtonFormField<String>(value:birdId,decoration:const InputDecoration(labelText:'Realizada por'),items:widget.birds.map((b)=>DropdownMenuItem(value:b['id'] as String,child:Text('${b['name']}'))).toList(),onChanged:(v)=>setState(()=>birdId=v)),
    const SizedBox(height:8),OutlinedButton.icon(onPressed:()async{final x=await ImagePicker().pickVideo(source:ImageSource.gallery,maxDuration:const Duration(seconds:30));if(x!=null){final saved=await _persistMedia(x,'capture_videos');if(saved!=null)setState(()=>video=saved);}},icon:const Icon(Icons.video_library),label:Text(video==null?'SELECCIONAR VÍDEO (MÁX. 30 S)':'VÍDEO SELECCIONADO')),if(video!=null)TextButton.icon(onPressed:()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>VideoScreen(path:video!))),icon:const Icon(Icons.play_circle_outline),label:const Text('REPRODUCIR VÍDEO')),const SizedBox(height:8),TextField(controller:date,decoration:const InputDecoration(labelText:'Fecha (AAAA-MM-DD)')),
  ])),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('CANCELAR')),FilledButton(onPressed:(){final parsedDate=DateTime.tryParse(date.text.trim());if(birdId==null||parsedDate==null){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Selecciona la paloma y escribe una fecha válida.')));return;}if(photo==null&&video==null){ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Añade una foto o un vídeo para guardar la captura.')));return;}Navigator.pop(context,{...?widget.initialCapture,'id':(widget.initialCapture == null ? DateTime.now().microsecondsSinceEpoch.toString() : widget.initialCapture!['id']),'birdId':birdId,'ring':ring.text.trim(),'date':date.text.trim(),'photo':photo,'video':video});},child:Text(widget.initialCapture==null?'GUARDAR':'GUARDAR CAMBIOS'))]);
}
class ReminderForm extends StatefulWidget {
  final Map<String,dynamic>? initialReminder;
  const ReminderForm({super.key,this.initialReminder});
  @override State<ReminderForm> createState()=>_ReminderFormState();
}
class _ReminderFormState extends State<ReminderForm>{
  late final TextEditingController title,date,note;
  late TimeOfDay selectedTime;
  String kind='Salud';
  bool alarm=true;
  String? photo;
  @override void initState(){
    super.initState();
    final r=widget.initialReminder;
    final now=DateTime.now();
    title=TextEditingController(text:r==null?'':r['title']?.toString()??'');
    date=TextEditingController(text:r==null?'${now.year.toString().padLeft(4,'0')}-${now.month.toString().padLeft(2,'0')}-${now.day.toString().padLeft(2,'0')}':r['date']?.toString()??'');
    final saved=(r==null?'09:00':r['time']?.toString()??'09:00').split(':');
    selectedTime=TimeOfDay(
      hour:int.tryParse(saved.first)??now.hour,
      minute:saved.length>1?(int.tryParse(saved[1])??0):now.minute,
    );
    note=TextEditingController(text:r==null?'':r['note']?.toString()??'');
    kind=r==null?'Salud':r['kind']?.toString()??'Salud';
    alarm=r==null?true:r['alarm']!=false;
    photo=r==null?null:r['photo']?.toString();
  }
  @override void dispose(){title.dispose();date.dispose();note.dispose();super.dispose();}
  String get _timeText=>'${selectedTime.hour.toString().padLeft(2,'0')}:${selectedTime.minute.toString().padLeft(2,'0')}';
  Future<void> _chooseDate() async {
    final parsed=DateTime.tryParse(date.text)??DateTime.now();
    final picked=await showDatePicker(
      context:context, initialDate:parsed,
      firstDate:DateTime(DateTime.now().year-1),
      lastDate:DateTime(DateTime.now().year+10,12,31),
      helpText:'FECHA DE LA ALARMA',
    );
    if(picked!=null) setState(()=>date.text='${picked.year.toString().padLeft(4,'0')}-${picked.month.toString().padLeft(2,'0')}-${picked.day.toString().padLeft(2,'0')}');
  }
  Future<void> _chooseTime() async {
    final picked=await showTimePicker(context:context,initialTime:selectedTime,helpText:'HORA DE LA ALARMA');
    if(picked!=null) setState(()=>selectedTime=picked);
  }
  @override Widget build(BuildContext context){
    final now=DateTime.now();
    final today='${now.day.toString().padLeft(2,'0')}/${now.month.toString().padLeft(2,'0')}/${now.year}';
    final phoneTime='${now.hour.toString().padLeft(2,'0')}:${now.minute.toString().padLeft(2,'0')}';
    return AlertDialog(
      title:Row(children:[const Icon(Icons.alarm,color:red),const SizedBox(width:8),Expanded(child:Text(widget.initialReminder==null?'Nueva alarma':'Editar alarma'))]),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        Container(padding:const EdgeInsets.all(12),decoration:BoxDecoration(color:navy,borderRadius:BorderRadius.circular(12)),child:Row(children:[
          const Icon(Icons.phone_android,color:red,size:26),const SizedBox(width:10),
          Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            const Text('HORA Y FECHA DEL TELÉFONO',style:TextStyle(color:Colors.white,fontSize:10,fontWeight:FontWeight.w900)),
            const SizedBox(height:4),Text('$today  ·  $phoneTime',style:const TextStyle(color:red,fontSize:19,fontWeight:FontWeight.w900)),
            const Text('Se usa la hora local configurada en tu Samsung.',style:TextStyle(color:Colors.white70,fontSize:10)),
          ]))
        ])),
        const SizedBox(height:12),
        TextField(controller:title,decoration:const InputDecoration(labelText:'Nombre del evento',prefixIcon:Icon(Icons.edit_calendar))),
        const SizedBox(height:8),
        DropdownButtonFormField<String>(value:kind,decoration:const InputDecoration(labelText:'Tipo de evento'),items:const ['Salud','Vacunación','Tratamiento','Limpieza','Cría','Otro'].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:(v)=>setState(()=>kind=v??'Salud')),
        const SizedBox(height:10),
        OutlinedButton.icon(onPressed:_chooseDate,icon:const Icon(Icons.calendar_month),label:Text('FECHA: ${date.text}')),
        const SizedBox(height:6),
        OutlinedButton.icon(onPressed:_chooseTime,icon:const Icon(Icons.access_time),label:Text('HORA DE LA ALARMA: $_timeText')),
        const SizedBox(height:8),
        TextField(controller:note,decoration:const InputDecoration(labelText:'Nota (opcional)',prefixIcon:Icon(Icons.notes))),
        const SizedBox(height:8),
        OutlinedButton.icon(onPressed:()async{
          final picked=await ImagePicker().pickImage(source:ImageSource.gallery,maxWidth:1600,maxHeight:1600,imageQuality:85);
          if(picked!=null){final saved=await _persistMedia(picked,'health_photos');if(saved!=null&&mounted)setState(()=>photo=saved);}
        },icon:const Icon(Icons.photo_library),label:Text(photo==null?'AÑADIR FOTO AL RECORDATORIO':'CAMBIAR FOTO')),
        if(photo!=null)Padding(padding:const EdgeInsets.only(top:8),child:ClipRRect(borderRadius:BorderRadius.circular(12),child:Image.file(File(photo!),height:110,fit:BoxFit.cover))),
        SwitchListTile(contentPadding:EdgeInsets.zero,title:const Text('Activar sonido de alarma',style:TextStyle(fontWeight:FontWeight.bold)),subtitle:const Text('El teléfono debe permitir alarmas y notificaciones de PALOMERO QBANO.'),value:alarm,onChanged:(v)=>setState(()=>alarm=v))
      ])),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(context),child:const Text('CANCELAR')),
        FilledButton.icon(onPressed:(){
          final parsed=DateTime.tryParse(date.text.trim());
          final h=selectedTime.hour,m=selectedTime.minute;
          if(title.text.trim().isEmpty||parsed==null){
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Escribe el nombre del evento y selecciona una fecha válida.')));
            return;
          }
          final time24='${h.toString().padLeft(2,'0')}:${m.toString().padLeft(2,'0')}';
          final r=widget.initialReminder;
          Navigator.pop(context,{
            ...?r,'id':r==null?DateTime.now().microsecondsSinceEpoch.toString():r['id'],
            'title':title.text.trim(),'kind':kind,'date':date.text.trim(),
            'time':time24,'note':note.text.trim(),'alarm':alarm,'photo':photo
          });
        },icon:const Icon(Icons.save),label:const Text('GUARDAR'))
      ]);
  }
}
class _GenealogyTree extends StatelessWidget {
  final Map<String,dynamic>? father,mother;final List<Map<String,dynamic>> children;
  const _GenealogyTree({required this.father,required this.mother,required this.children});
  Widget _parent(String label,Map<String,dynamic>? bird,Color color)=>Expanded(child:Container(padding:const EdgeInsets.all(10),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(12)),child:Column(children:[Icon(Icons.flutter_dash,color:color,size:25),Text(label,style:TextStyle(color:color,fontSize:10,fontWeight:FontWeight.w900)),const SizedBox(height:4),Text(bird==null?'Sin asignar':'${bird['name']}',textAlign:TextAlign.center,style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold,fontSize:12)),Text(bird==null?'':'Anillo: ${bird['ring']}',style:const TextStyle(color:muted,fontSize:10))])));
  @override Widget build(BuildContext context)=>Container(padding:const EdgeInsets.all(14),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(16),border:Border.all(color:const Color(0xFFE8DDEA))),child:Column(children:[Row(children:[_parent('PADRE',father,blue),const SizedBox(width:10),_parent('MADRE',mother,red)]),const Padding(padding:EdgeInsets.symmetric(vertical:7),child:Icon(Icons.account_tree,color:muted)),const Text('DESCENDENCIA',style:TextStyle(color:navy,fontSize:10,fontWeight:FontWeight.w900)),if(children.isEmpty)const Padding(padding:EdgeInsets.only(top:6),child:Text('Sin descendencia registrada',style:TextStyle(color:muted,fontSize:11))),...children.map((b)=>ListTile(dense:true,contentPadding:EdgeInsets.zero,leading:const Icon(Icons.flutter_dash,color:blue),title:Text('${b['name']}',style:const TextStyle(color:navy,fontWeight:FontWeight.bold,fontSize:12)),subtitle:Text('Anillo: ${b['ring']} · ${b['sex']}',style:const TextStyle(color:muted,fontSize:10))))]));
}

class PairForm extends StatefulWidget {final List<Map<String,dynamic>> males,females;const PairForm({super.key,required this.males,required this.females});@override State<PairForm> createState()=>_PairFormState();}
class _PairFormState extends State<PairForm>{
  String? male,female;@override void initState(){super.initState();male=widget.males.first['id'];female=widget.females.first['id'];}
  @override Widget build(BuildContext context)=>AlertDialog(title:const Text('Crear nueva pareja'),content:Column(mainAxisSize:MainAxisSize.min,children:[
    DropdownButtonFormField<String>(value:male,decoration:const InputDecoration(labelText:'Macho'),items:widget.males.map((b)=>DropdownMenuItem(value:b['id'] as String,child:Text('${b['name']}'))).toList(),onChanged:(v)=>setState(()=>male=v)),
    const SizedBox(height:10),DropdownButtonFormField<String>(value:female,decoration:const InputDecoration(labelText:'Hembra'),items:widget.females.map((b)=>DropdownMenuItem(value:b['id'] as String,child:Text('${b['name']}'))).toList(),onChanged:(v)=>setState(()=>female=v))
  ]),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('CANCELAR')),FilledButton(onPressed:()=>Navigator.pop(context,{'id':DateTime.now().microsecondsSinceEpoch.toString(),'maleId':male,'femaleId':female}),child:const Text('GUARDAR'))]);
}

class VideoScreen extends StatelessWidget {
  final String path;
  const VideoScreen({super.key, required this.path});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Vídeo de la captura')),
    backgroundColor: Colors.black,
    body: Center(child: VideoPreview(path: path)),
  );
}

class VideoPreview extends StatefulWidget {
  final String path;
  const VideoPreview({super.key, required this.path});
  @override
  State<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<VideoPreview> {
  VideoPlayerController? _controller;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _initializeVideo();
  }

  Future<void> _initializeVideo() async {
    try {
      final file = File(widget.path);
      if (!await file.exists()) {
        throw Exception('El archivo de vídeo no existe en el almacenamiento de la aplicación.');
      }
      if (await file.length() == 0) {
        throw Exception('El archivo de vídeo está vacío.');
      }

      final controller = VideoPlayerController.file(
        file,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: false),
      );
      _controller = controller;
      controller.addListener(_videoListener);

      await controller.initialize();
      await controller.setLooping(false);
      if (!mounted) return;
      setState(() => _loading = false);

      // Al abrir el vídeo, comenzar la reproducción automáticamente.
      await controller.play();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'No se pudo reproducir este vídeo. $e';
      });
    }
  }

  void _videoListener() {
    final controller = _controller;
    if (!mounted || controller == null) return;
    if (controller.value.hasError) {
      setState(() {
        _loading = false;
        _error = controller.value.errorDescription ?? 'Error del reproductor de vídeo.';
      });
    } else {
      setState(() {});
    }
  }

  Future<void> _togglePlayback() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    try {
      if (controller.value.isPlaying) {
        await controller.pause();
      } else {
        if (controller.value.position >= controller.value.duration) {
          await controller.seekTo(Duration.zero);
        }
        await controller.play();
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo continuar la reproducción. $e');
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_videoListener);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, color: Colors.white, size: 42),
            const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () {
                setState(() {
                  _error = null;
                  _loading = true;
                  _controller = null;
                });
                _initializeVideo();
              },
              icon: const Icon(Icons.refresh),
              label: const Text('INTENTAR DE NUEVO'),
            ),
          ],
        ),
      );
    }
    if (_loading || controller == null || !controller.value.isInitialized) {
      return const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: Colors.white),
          SizedBox(height: 12),
          Text('Cargando vídeo...', style: TextStyle(color: Colors.white)),
        ],
      );
    }

    final value = controller.value;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: value.aspectRatio > 0 ? value.aspectRatio : 16 / 9,
            child: VideoPlayer(controller),
          ),
          VideoProgressIndicator(
            controller,
            allowScrubbing: true,
            padding: const EdgeInsets.symmetric(vertical: 14),
            colors: const VideoProgressColors(
              playedColor: red,
              bufferedColor: Colors.white54,
              backgroundColor: Colors.white24,
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                color: Colors.white,
                iconSize: 42,
                onPressed: () => controller.seekTo(Duration.zero),
                icon: const Icon(Icons.replay),
              ),
              IconButton(
                color: Colors.white,
                iconSize: 58,
                onPressed: _togglePlayback,
                icon: Icon(value.isPlaying ? Icons.pause_circle : Icons.play_circle),
              ),
              IconButton(
                color: Colors.white,
                iconSize: 42,
                onPressed: () => controller.seekTo(value.position + const Duration(seconds: 10)),
                icon: const Icon(Icons.forward_10),
              ),
            ],
          ),
          Text(
            '${value.position.inMinutes.toString().padLeft(2, '0')}:${(value.position.inSeconds % 60).toString().padLeft(2, '0')} / ${value.duration.inMinutes.toString().padLeft(2, '0')}:${(value.duration.inSeconds % 60).toString().padLeft(2, '0')}',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class BirdPhotoGallery extends StatefulWidget {
  final String name;final List<String> paths;final int initialIndex;
  const BirdPhotoGallery({super.key,required this.name,required this.paths,required this.initialIndex});
  @override State<BirdPhotoGallery> createState()=>_BirdPhotoGalleryState();
}
class _BirdPhotoGalleryState extends State<BirdPhotoGallery>{
  late final PageController controller;late int index;
  @override void initState(){super.initState();index=widget.initialIndex;controller=PageController(initialPage:index);}
  @override void dispose(){controller.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>Scaffold(backgroundColor:Colors.black,appBar:AppBar(backgroundColor:Colors.black,foregroundColor:Colors.white,title:Text(widget.name,style:const TextStyle(fontSize:16)),actions:[Center(child:Padding(padding:const EdgeInsets.only(right:16),child:Text('${index+1}/${widget.paths.length}',style:const TextStyle(color:Colors.white70))))]),body:PageView.builder(controller:controller,itemCount:widget.paths.length,onPageChanged:(v)=>setState(()=>index=v),itemBuilder:(context,i)=>Center(child:InteractiveViewer(minScale:1,maxScale:5,panEnabled:true,scaleEnabled:true,child:Image.file(File(widget.paths[i]),fit:BoxFit.contain,errorBuilder:(_,__,___)=>const Icon(Icons.broken_image,color:Colors.white54,size:60))))));
}

class Photo extends StatelessWidget {
  final String? path;final double size;const Photo({super.key,this.path,required this.size});
  @override Widget build(BuildContext context){final exists=path!=null&&path!.isNotEmpty&&File(path!).existsSync();return ClipRRect(borderRadius:BorderRadius.circular(14),child:Container(width:size,height:size,color:panel,child:exists?Image.file(File(path!),fit:BoxFit.cover,errorBuilder:(_,__,___)=>Icon(Icons.broken_image_outlined,color:muted,size:size*.48)):Icon(Icons.flutter_dash,color:blue,size:size*.48)));}
}
class _Label extends StatelessWidget {
  final String title;final int? count;final Color color;const _Label(this.title,this.count,this.color);
  @override Widget build(BuildContext context)=>Row(children:[Expanded(child:Text(title,style:TextStyle(color:color,fontWeight:FontWeight.w900,fontSize:12,letterSpacing:.5))),if(count!=null)Text('$count',style:const TextStyle(color:muted,fontWeight:FontWeight.bold))]);
}
class _Empty extends StatelessWidget {final String text;const _Empty(this.text);@override Widget build(BuildContext context)=>Padding(padding:const EdgeInsets.symmetric(vertical:18),child:Text(text,style:const TextStyle(color:muted,fontSize:12)));}
class _InfoBox extends StatelessWidget {final Map<String,dynamic> rows;const _InfoBox({required this.rows});@override Widget build(BuildContext context)=>Container(padding:const EdgeInsets.all(15),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(16),border:Border.all(color:const Color(0xFFE8DDEA))),child:Column(children:rows.entries.map((e)=>Padding(padding:const EdgeInsets.symmetric(vertical:8),child:Row(children:[Expanded(child:Text(e.key,style:const TextStyle(color:Colors.white70,fontSize:12))),Text('${e.value}',style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold))]))).toList()));}
class HealthPage extends StatefulWidget {
  final String loftName;
  final List<Map<String,dynamic>> reminders;
  final VoidCallback onAdd;
  final Future<void> Function(Map<String,dynamic>) onEdit,onDelete;
  const HealthPage({super.key,this.loftName='TEAM CERRAO',required this.reminders,required this.onAdd,required this.onEdit,required this.onDelete});
  @override State<HealthPage> createState()=>_HealthPageState();
}
class _HealthPageState extends State<HealthPage> {
  DateTime selectedDate=DateTime.now();
  bool showAll=false;
  @override Widget build(BuildContext context){
    final ordered=[...widget.reminders]..sort((a,b)=>('${a['date']} ${a['time']??'09:00'}').compareTo('${b['date']} ${b['time']??'09:00'}'));
    final selectedKey='${selectedDate.year.toString().padLeft(4,'0')}-${selectedDate.month.toString().padLeft(2,'0')}-${selectedDate.day.toString().padLeft(2,'0')}';
    final dayEvents=ordered.where((r)=>(r['date']??'').toString()==selectedKey).toList();
    final visible=showAll?ordered:dayEvents;
    return Column(children:[
      TopHeader(loftName:widget.loftName,title:'Salud',subtitle:'Almanaque, tratamientos y cuidados del palomar'),
      Expanded(child:ListView(padding:const EdgeInsets.all(14),children:[
        Container(padding:const EdgeInsets.all(15),decoration:BoxDecoration(color:navy,borderRadius:BorderRadius.circular(18)),child:const Row(children:[Icon(Icons.calendar_month,color:Colors.white,size:30),SizedBox(width:12),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('ALMANAQUE DEL PALOMAR',style:TextStyle(color:Colors.white,fontWeight:FontWeight.w900)),SizedBox(height:4),Text('Selecciona un día para consultar vacunas, tratamientos y cuidados.',style:TextStyle(color:Color(0xFFE9DFF0),fontSize:11))]))])),
        const SizedBox(height:12),
        Card(color:panel,elevation:0,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16),side:const BorderSide(color:Color(0xFFDCE4EB))),child:Padding(padding:const EdgeInsets.symmetric(horizontal:8,vertical:6),child:CalendarDatePicker(
          initialDate:selectedDate,
          firstDate:DateTime(DateTime.now().year-3),
          lastDate:DateTime(DateTime.now().year+8,12,31),
          onDateChanged:(d)=>setState(() { selectedDate=d; showAll=false; }),
        ))),
        const SizedBox(height:10),
        Row(children:[
          Expanded(child:Text(showAll?'TODOS LOS EVENTOS':'EVENTOS DEL $selectedKey',style:const TextStyle(color:Colors.white,fontWeight:FontWeight.w900,fontSize:12))),
          TextButton(onPressed:()=>setState(()=>showAll=!showAll),child:Text(showAll?'VER DÍA':'VER TODOS',style:const TextStyle(color:Colors.white,fontWeight:FontWeight.bold))),
        ]),
        if(visible.isEmpty) _Empty(showAll?'Todavía no hay eventos en el almanaque.':'No hay eventos para este día. Selecciona otra fecha o añade uno.'),
        ...visible.map((r)=>Card(elevation:0,color:Colors.white,margin:const EdgeInsets.only(bottom:9),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(15),side:const BorderSide(color:Color(0xFFDCE4EB))),child:ListTile(
          leading:(r['photo']??'').toString().isNotEmpty?Photo(path:r['photo'],size:48):Icon(r['alarm']==true?Icons.alarm_on:Icons.event_note,color:r['alarm']==true?red:blue),
          title:Text(r['title']?.toString()??'Evento',style:const TextStyle(color:navy,fontWeight:FontWeight.w800)),
          subtitle:Text('${r['kind']??'Salud'} · ${r['date']} · ${r['time']??'09:00'}\n${r['alarm']==true?'Alarma activada':'Sin alarma'} · ${r['note']??''}',style:const TextStyle(color:muted,fontSize:11)),isThreeLine:true,
          trailing:PopupMenuButton<String>(onSelected:(v){if(v=='edit')widget.onEdit(r);if(v=='delete')widget.onDelete(r);},itemBuilder:(_)=>const [PopupMenuItem(value:'edit',child:Text('Editar')),PopupMenuItem(value:'delete',child:Text('Eliminar'))]),
        ))),
        const SizedBox(height:8),
        FilledButton.icon(onPressed:widget.onAdd,icon:const Icon(Icons.add_alarm),label:const Text('AÑADIR EVENTO Y ALARMA'),style:FilledButton.styleFrom(backgroundColor:red,padding:const EdgeInsets.all(15))),
      ]))
    ]);
  }
}
