import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../app_theme.dart';
import '../utils/build_info.dart';
import '../services/supabase_service.dart';
import '../services/theme_controller.dart';
import 'accelerometer_screen.dart';
import 'bible_screen.dart';
import 'currency_converter_screen.dart';
import 'date_calculator_screen.dart';
import 'gps_tracker_screen.dart';
import 'gym_chrono_screen.dart';
import 'harpa_screen.dart';
import 'home_shell.dart' show showNoInternetBanner;
import 'job_reply_screen.dart';
import 'til_screen.dart';
import 'product_scanner_screen.dart';
import 'nutrition_report_screen.dart';
import 'people_screen.dart';
import 'profile_screen.dart';
import 'recipes_screen.dart';
import 'relays_screen.dart';
import 'report_screen.dart';
import 'time_calculator_screen.dart';
import 'timezone_screen.dart';
import 'utilities_screen.dart';

/// "Mais" tab: profile header at the top, then a list of utilities,
/// each opening its own screen.
class MoreScreen extends StatefulWidget {
  const MoreScreen({super.key});

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  Map<String, dynamic>? _profile;
  StreamSubscription<AuthState>? _authSubscription;

  @override
  void initState() {
    super.initState();
    if (_isAuthenticated) _loadProfile();
    _authSubscription = SupabaseService.authDataChanges.listen(
      (data) {
        if (mounted) {
          setState(() {
            if (data.session == null) _profile = null;
          });
          if (data.session != null) _loadProfile();
        }
      },
      onError: (error) {
        if (SupabaseService.isNetworkError(error)) showNoInternetBanner();
      },
    );
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    super.dispose();
  }

  bool get _isAuthenticated => SupabaseService.currentUser != null;

  Future<void> _loadProfile() async {
    try {
      final profile = await SupabaseService.getProfile();
      if (mounted) setState(() => _profile = profile);
    } catch (_) {}
  }

  void _push(Widget screen) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text('Mais', style: AppTheme.headingLarge),
                ),
                const _BuildStamp(),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Perfil e utilidades',
              style: AppTheme.bodyText.copyWith(color: AppTheme.mediumBrown),
            ),
            const SizedBox(height: 20),
            _buildProfileCard(),
            const SizedBox(height: 12),
            const _AppearanceCard(),
            const SizedBox(height: 24),
            _buildUtilityTile(
              icon: Icons.alternate_email,
              title: 'Pessoas',
              subtitle: 'Apelidos para marcar com @ nas tarefas',
              screen: const PeopleScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.work_outline,
              title: 'Responder recrutador',
              subtitle:
                  'O assistente escreve a resposta para e-mails e LinkedIn',
              screen: const JobReplyScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.auto_awesome_outlined,
              title: 'TIL',
              subtitle: 'Curiosidade em imagem, traduzida pelo Qwen',
              screen: const TilScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.restaurant_menu_outlined,
              title: 'Receitas',
              subtitle: 'O que fazer, e o que isso rende',
              screen: const RecipesScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.insert_chart_outlined,
              title: 'Relatório de gastos',
              subtitle: 'Gráficos mensais das compras',
              screen: const ReportScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.monitor_heart_outlined,
              title: 'Relatório de nutrição',
              subtitle: 'O que comeu e os nutrientes, para imprimir',
              screen: const NutritionReportScreen(),
            ),
            // Reads another site's page in a WebView: a browser won't
            // let a page do that.
            if (!kIsWeb)
              _buildUtilityTile(
                icon: Icons.qr_code_scanner,
                title: 'Escanear produto',
                subtitle: 'Importe a tabela nutricional de um site',
                screen: const ProductScannerScreen(),
              ),
            _buildUtilityTile(
              icon: Icons.timer,
              title: 'Cronômetro de treino',
              subtitle: 'AMRAP, EMOM, Tabata e intervalos',
              screen: const GymChronoScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.calendar_month_outlined,
              title: 'Calculadora de datas',
              subtitle: 'Somar dias e diferença entre datas',
              screen: const DateCalculatorScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.timer_outlined,
              title: 'Calculadora de horas',
              subtitle: 'Somar e subtrair hh:mm:ss',
              screen: const TimeCalculatorScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.currency_exchange,
              title: 'Conversor de moedas',
              subtitle: 'BRL, USD e EUR',
              screen: const CurrencyConverterScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.public,
              title: 'Fusos horários',
              subtitle: 'Brasília, Lisboa e EUA',
              screen: const TimezoneScreen(),
            ),
            // Phone sensors, recorded to the device.
            if (!kIsWeb) ...[
              _buildUtilityTile(
                icon: Icons.vibration,
                title: 'Acelerômetro',
                subtitle: 'Gravar e enviar leituras',
                screen: const AccelerometerScreen(),
              ),
              _buildUtilityTile(
                icon: Icons.gps_fixed,
                title: 'Rastreador GPS',
                subtitle: 'Grave rotas e exporte em GPX',
                screen: const GpsTrackerScreen(),
              ),
            ],
            _buildUtilityTile(
              icon: Icons.water_drop_outlined,
              title: 'Água e energia',
              subtitle: 'Leituras dos medidores, gasto e previsão',
              screen: const UtilitiesScreen(),
            ),
            // The relays answer plain http on the home network, which
            // an https page is not allowed to call.
            if (!kIsWeb)
              _buildUtilityTile(
                icon: Icons.power_settings_new,
                title: 'Tomadas',
                subtitle: 'Ligar e desligar os relés de casa',
                screen: const RelaysScreen(),
              ),
            _buildUtilityTile(
              icon: Icons.library_music_outlined,
              title: 'Harpa Cristã',
              subtitle: '640 hinos para ler e pesquisar',
              screen: const HarpaScreen(),
            ),
            _buildUtilityTile(
              icon: Icons.menu_book_outlined,
              title: 'Bíblia',
              subtitle: 'NVI - 66 livros para ler e pesquisar',
              screen: const BibleScreen(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileCard() {
    final user = SupabaseService.currentUser;
    final displayName =
        _profile?['display_name'] ??
        user?.email?.split('@').first ??
        'Visitante';
    final subtitle = _isAuthenticated
        ? (user?.email ?? '')
        : 'Toque para entrar ou criar conta';

    return GestureDetector(
      onTap: () => _push(const ProfileScreen()),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          boxShadow: AppTheme.cardShadow,
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                gradient: AppTheme.primaryGradient,
                shape: BoxShape.circle,
                boxShadow: AppTheme.accentShadow,
              ),
              child: Center(
                child: _isAuthenticated
                    ? Text(
                        displayName.isNotEmpty
                            ? displayName[0].toUpperCase()
                            : '?',
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.person, color: Colors.white, size: 28),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _isAuthenticated ? displayName : 'Perfil',
                    style: AppTheme.sectionTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: AppTheme.caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: AppTheme.mediumBrown),
          ],
        ),
      ),
    );
  }

  Widget _buildUtilityTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required Widget screen,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          onTap: () => _push(screen),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryOrange.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
                  ),
                  child: Icon(icon, color: AppTheme.primaryOrange, size: 22),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: AppTheme.valueBold),
                      const SizedBox(height: 2),
                      Text(subtitle, style: AppTheme.caption),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: AppTheme.mediumBrown),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Light / dark / follow the phone. Saved on this device only.
class _AppearanceCard extends StatelessWidget {
  const _AppearanceCard();

  @override
  Widget build(BuildContext context) {
    final controller = ThemeController.instance;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                AppTheme.isDark
                    ? Icons.dark_mode_outlined
                    : Icons.light_mode_outlined,
                color: AppTheme.primaryOrange,
                size: 22,
              ),
              const SizedBox(width: 12),
              Text('Aparência', style: AppTheme.valueBold),
            ],
          ),
          const SizedBox(height: 12),
          ListenableBuilder(
            listenable: controller,
            builder: (context, _) => SizedBox(
              width: double.infinity,
              child: SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text('Claro'),
                    icon: Icon(Icons.light_mode_outlined, size: 18),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text('Escuro'),
                    icon: Icon(Icons.dark_mode_outlined, size: 18),
                  ),
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('Sistema'),
                    icon: Icon(Icons.brightness_auto_outlined, size: 18),
                  ),
                ],
                selected: {controller.mode},
                onSelectionChanged: (s) => controller.setMode(s.first),
                style: SegmentedButton.styleFrom(
                  foregroundColor: AppTheme.mediumBrown,
                  selectedForegroundColor: Colors.white,
                  selectedBackgroundColor: AppTheme.primaryOrange,
                  side: BorderSide(color: AppTheme.borderBrown),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Top right of "Mais": when this build was compiled (app) or published
/// (web), in GMT-3. Nothing when the build carries no stamp.
class _BuildStamp extends StatelessWidget {
  const _BuildStamp();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DateTime?>(
      future: BuildInfo.time(),
      builder: (context, snap) {
        final t = snap.data;
        if (t == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                BuildInfo.label,
                style: AppTheme.caption.copyWith(fontSize: 11),
              ),
              Text(
                '${BuildInfo.formatGmt3(t)} (GMT-3)',
                style: AppTheme.caption.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
