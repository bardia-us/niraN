import 'package:flutter/material.dart';

import '../../core/widgets/niran_toast.dart';

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/localization/app_strings.dart';
import '../../core/desktop_feedback.dart';
import '../../core/platform/native_models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/glass_dialog.dart';
import '../../core/widgets/server_name_label.dart';
import '../../core/widgets/glass_menu.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/live_liquid_glass.dart';
import '../../core/widgets/interactive_depth.dart';

import '../../core/widgets/operation_error.dart';
import '../vpn/app_controller.dart';
import 'server_information_screen.dart';
import 'aether_profile_screen.dart';

class ServersScreen extends ConsumerStatefulWidget {
  const ServersScreen({super.key});

  @override
  ConsumerState<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends ConsumerState<ServersScreen>
    with TickerProviderStateMixin {
  static const _collapseKeys = {
    'subscription': 'subscriptionServersCollapsed',
    'aether': 'aetherServersCollapsed',
  };
  final _groupMotion = <String, AnimationController>{};
  final Set<String> _removing = {};
  String? _dragGroup;
  final _aetherHeader = GlobalKey();
  String _t(String en, String fa) =>
      Localizations.localeOf(context).languageCode == 'fa' ? fa : en;
  final ScrollController _scroll = ScrollController(debugLabel: 'servers');
  @override
  void initState() {
    super.initState();
    final settings = ref.read(appControllerProvider).asData?.value.settings;
    for (final (group, collapsed) in [
      ('subscription', settings?.subscriptionServersCollapsed ?? false),
      ('aether', settings?.aetherServersCollapsed ?? false),
    ]) {
      _groupMotion[group] =
          AnimationController(
            vsync: this,
            value: collapsed ? 0 : 1,
            duration: const Duration(milliseconds: 240),
            reverseDuration: const Duration(milliseconds: 200),
          )..addStatusListener((status) {
            if (status == AnimationStatus.dismissed) setState(() {});
          });
    }
  }

  @override
  void dispose() {
    for (final motion in _groupMotion.values) {
      motion.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settingsProvider = appControllerProvider.select(
      (value) => (
        value.asData?.value.settings.subscriptionServersCollapsed ?? false,
        value.asData?.value.settings.aetherServersCollapsed ?? false,
      ),
    );
    final (subscriptionCollapsed, aetherCollapsed) = ref.watch(
      settingsProvider,
    );
    ref.listen(settingsProvider, (previous, next) {
      final reduced = MediaQuery.disableAnimationsOf(context);
      for (final (group, wasCollapsed, nowCollapsed) in [
        ('subscription', previous?.$1, next.$1),
        ('aether', previous?.$2, next.$2),
      ]) {
        if (wasCollapsed == nowCollapsed) continue;
        final motion = _groupMotion[group]!;
        if (reduced) {
          motion.value = nowCollapsed ? 0 : 1;
        } else if (nowCollapsed) {
          motion.animateBack(0, curve: Curves.easeInOutCubic);
        } else {
          motion.animateTo(1, curve: Curves.easeInOutCubic);
        }
      }
    });
    final view = ref.watch(
      appControllerProvider.select((value) {
        final app = value.asData?.value;
        return (
          servers: app?.servers ?? const <ServerInfo>[],
          isPinging: app?.isPinging ?? false,
          isRefreshing: app?.isRefreshing ?? false,
          configured: app?.subscriptionConfigured ?? false,
        );
      }),
    );
    final app = AppSnapshot(
      servers: view.servers,
      isPinging: view.isPinging,
      isRefreshing: view.isRefreshing,
      subscriptionConfigured: view.configured,
    );
    final controller = ref.read(appControllerProvider.notifier);
    final groups = <String, List<ServerInfo>>{
      'subscription': app.servers.where((s) => !s.isAether).toList(),
      'aether': app.servers.where((s) => s.isAether).toList(),
    };
    final collapsed = {
      'subscription': subscriptionCollapsed,
      'aether': aetherCollapsed,
    };
    final entries = <(String, ServerInfo?)>[
      for (final group in groups.entries) ...[
        (group.key, null),
        if (!collapsed[group.key]! || !_groupMotion[group.key]!.isDismissed)
          for (final server in group.value) (group.key, server),
      ],
    ];
    const headerHeight = 76.0;
    return Stack(
      children: [
        Positioned.fill(
          child: ScrollbarTheme(
            data: Theme.of(context).scrollbarTheme.copyWith(
              mainAxisMargin: headerHeight + 12,
              crossAxisMargin: 3,
              thickness: WidgetStateProperty.resolveWith(
                (states) =>
                    states.contains(WidgetState.hovered) ||
                        states.contains(WidgetState.dragged)
                    ? 6
                    : 3,
              ),
              radius: const Radius.circular(8),
            ),
            child: Scrollbar(
              controller: _scroll,
              thumbVisibility: true,
              interactive: true,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(scrollbars: false),
                child: ReorderableListView.builder(
                  key: const PageStorageKey('servers-scroll'),
                  scrollController: _scroll,
                  scrollCacheExtent: const ScrollCacheExtent.pixels(360),
                  buildDefaultDragHandles: false,
                  itemCount: entries.length,
                  padding: EdgeInsets.fromLTRB(
                    20,
                    headerHeight + 16,
                    20,
                    16 + MediaQuery.paddingOf(context).bottom,
                  ),
                  // Entries include non-draggable group headers; map the drop
                  // back to the stable server IDs before applying global indices.
                  // ignore: deprecated_member_use
                  onReorder: (oldIndex, newIndex) => _reorderGroup(
                    context,
                    controller,
                    app.servers,
                    entries,
                    oldIndex,
                    newIndex,
                  ),
                  onReorderStart: (index) => _dragGroup = entries[index].$1,
                  onReorderEnd: (_) => _dragGroup = null,
                  dragBoundaryProvider: (_) => _ServerSectionBoundary(() {
                    final box = context.findRenderObject() as RenderBox;
                    final viewport = box.localToGlobal(Offset.zero) & box.size;
                    final header = _aetherHeader.currentContext
                        ?.findRenderObject();
                    var top = viewport.top + headerHeight;
                    var bottom = viewport.bottom;
                    if (header is RenderBox && header.hasSize) {
                      final rect =
                          header.localToGlobal(Offset.zero) & header.size;
                      if (_dragGroup == 'aether') {
                        top = rect.bottom.clamp(top, bottom);
                      } else {
                        bottom = rect.top.clamp(top, bottom);
                      }
                    }
                    return Rect.fromLTRB(
                      viewport.left,
                      top,
                      viewport.right,
                      bottom,
                    );
                  }),
                  proxyDecorator: (child, index, animation) => child,
                  itemBuilder: (context, index) {
                    final (group, server) = entries[index];
                    final motion = _groupMotion[group]!;
                    if (server == null) {
                      return Padding(
                        key: ValueKey('server-group-$group'),
                        padding: const EdgeInsets.only(bottom: 8),
                        child: GlassSurface(
                          key: group == 'aether' ? _aetherHeader : null,
                          radius: 13,
                          blur: 3,
                          style: GlassSurfaceStyle.flat,
                          child: Material(
                            type: MaterialType.transparency,
                            child: Theme(
                              data: Theme.of(context).copyWith(
                                splashFactory: NoSplash.splashFactory,
                                highlightColor: Colors.transparent,
                              ),
                              child: ListTile(
                                key: ValueKey('server-group-toggle-$group'),
                                hoverColor: Theme.of(
                                  context,
                                ).colorScheme.onSurface.withValues(alpha: .05),
                                leading: Icon(
                                  group == 'aether'
                                      ? Icons.auto_awesome_rounded
                                      : Icons.cloud_outlined,
                                ),
                                title: Text(
                                  '${group == 'aether' ? 'Aether' : _t('Subscription', 'اشتراک')} (${groups[group]!.length})',
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (group == 'aether') ...[
                                      IconButton(
                                        tooltip: _t(
                                          'About Aether',
                                          'دربارهٔ اتر',
                                        ),
                                        icon: const Icon(
                                          Icons.help_outline_rounded,
                                        ),
                                        onPressed: () =>
                                            _showAetherInfo(context),
                                      ),
                                      IconButton(
                                        key: const ValueKey('aether-add'),

                                        icon: const Icon(Icons.add_rounded),
                                        onPressed: () =>
                                            Navigator.of(context).push(
                                              MaterialPageRoute<bool>(
                                                builder: (_) =>
                                                    const AetherProfileScreen(),
                                              ),
                                            ),
                                      ),
                                    ],
                                    RotationTransition(
                                      turns: Tween<double>(
                                        begin: 0,
                                        end: .5,
                                      ).animate(motion),
                                      child: const Icon(
                                        Icons.expand_more_rounded,
                                      ),
                                    ),
                                  ],
                                ),
                                onTap: () => _perform(
                                  context,
                                  () => controller.updateSettings({
                                    _collapseKeys[group]!: !collapsed[group]!,
                                  }),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }
                    final brightness = Theme.of(context).brightness;
                    return SizeTransition(
                      key: ValueKey('${brightness.name}:${server.id}'),
                      sizeFactor: motion,
                      alignment: Alignment.topCenter,
                      child: IgnorePointer(
                        ignoring: collapsed[group]!,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: TweenAnimationBuilder<double>(
                            tween: Tween(
                              begin: 1,
                              end: _removing.contains(server.id) ? 0 : 1,
                            ),
                            duration: Duration(
                              milliseconds:
                                  MediaQuery.disableAnimationsOf(context)
                                  ? 0
                                  : 180,
                            ),
                            curve: Curves.easeInOutCubic,
                            builder: (context, value, child) => ClipRect(
                              child: Align(
                                heightFactor: value,
                                child: IgnorePointer(
                                  ignoring: value < 1,
                                  child: Transform.scale(
                                    scale: .93 + .07 * value,
                                    child: child,
                                  ),
                                ),
                              ),
                            ),
                            child: RepaintBoundary(
                              child: InteractiveDepth(
                                key: ValueKey('server-depth-${server.id}'),
                                radius: 13,
                                enabled: false,
                                reducedEffects: false,
                                // Server rows use one deterministic hover lift. The
                                // pointer-following tilt made the card visibly move a
                                // second time after the initial hover transition.
                                tiltEnabled: false,
                                // Transforming the row while the handle's long-press
                                // recognizer is active makes desktop reorder gestures
                                // unreliable. Keep hover depth, but let the handle own
                                // the press sequence without moving its render box.
                                pressEnabled: false,
                                child: ReorderableDelayedDragStartListener(
                                  key: ValueKey('server-drag-${server.id}'),
                                  index: index,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTapDown: (_) => _dragGroup = group,

                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(13),
                                        border: server.selected
                                            ? Border.all(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .primary
                                                    .withValues(alpha: .7),
                                                width: 1.4,
                                              )
                                            : null,
                                      ),
                                      child: GlassSurface(
                                        radius: 13,
                                        blur: 3,
                                        style: GlassSurfaceStyle.flat,
                                        overlayColor: server.selected
                                            ? Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                                  .withValues(alpha: .22)
                                            : null,
                                        child: Material(
                                          type: MaterialType.transparency,
                                          child: ListTile(
                                            key: ValueKey(
                                              'server-row-${server.id}',
                                            ),
                                            splashColor: Theme.of(context)
                                                .colorScheme
                                                .primary
                                                .withValues(alpha: .10),
                                            hoverColor: Colors.transparent,
                                            focusColor: Colors.transparent,
                                            leading: _SelectionIndicator(
                                              selected: server.selected,
                                              reducedEffects: false,
                                            ),
                                            title: _ServerTitle(server: server),
                                            subtitle: Text(
                                              server.isAether
                                                  ? server.aetherDescription
                                                  : '${server.protocol}  ${server.transport}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            trailing: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                _Latency(server: server),
                                                const SizedBox(width: 14),
                                                GlassActionMenu<String>(
                                                  key: ValueKey(
                                                    'server-menu-${server.id}',
                                                  ),
                                                  tooltip: context.s(
                                                    'serverActions',
                                                  ),
                                                  icon: const Icon(
                                                    Icons.more_vert_rounded,
                                                  ),
                                                  items: _serverMenuItems(
                                                    context,
                                                    server,
                                                  ),
                                                  onSelected: (action) =>
                                                      _handleAction(
                                                        context,
                                                        controller,
                                                        server,
                                                        action,
                                                      ),
                                                ),
                                              ],
                                            ),
                                            onTap: () => _perform(
                                              context,
                                              () => controller.selectServer(
                                                server.id,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 6,
          left: 20,
          right: 20,
          child: RepaintBoundary(
            child: _ServersGlassHeader(
              height: headerHeight,
              serverCount: app.servers.length,
              menu: GlassActionMenu<String>(
                key: const Key('servers-menu-button'),
                tooltip: context.s('serverActions'),
                items: _pageMenuItems(context),
                onSelected: (action) =>
                    _handlePageAction(context, controller, action),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showAetherInfo(BuildContext context) => showNirangDialog<void>(
    context: context,
    builder: (context) => NirangAlertDialog(
      title: const Text('Aether'),
      content: Text(
        _t(
          'Aether is independent of your subscription servers. It has no subscription quota; your internet provider can still charge for traffic.\n\nSpeed and availability depend on your network. Customize the connection mode and scan for a suitable IP. Psiphon is optional; country availability and a fixed exit IP are not guaranteed.',
          'اتر از سرورهای اشتراک جداست و سهمیهٔ اشتراک را مصرف نمی‌کند. استفاده‌اش رایگان و بدون محدودیت حجمیِ اشتراک است؛ هزینهٔ اینترنت اپراتور همچنان حساب می‌شود.\n\nسرعت و دسترسی به شبکهٔ شما بستگی دارد. نوع اتصال را انتخاب کن و IP مناسب پیدا کن. سایفون اختیاری است و کشور یا IP ثابت تضمین نمی‌شود.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_t('Got it', 'متوجه شدم')),
        ),
      ],
    ),
  );
  void _reorderGroup(
    BuildContext context,
    AppController controller,
    List<ServerInfo> servers,
    List<(String, ServerInfo?)> entries,
    int oldIndex,
    int newIndex,
  ) {
    final source = entries[oldIndex];
    if (source.$2 == null) return;
    final remaining = [...entries]..removeAt(oldIndex);
    if (newIndex > oldIndex) newIndex--;
    String? destination;
    for (var i = newIndex - 1; i >= 0; i--) {
      if (remaining[i].$2 == null) {
        destination = remaining[i].$1;
        break;
      }
    }
    if (destination != source.$1) return;
    final oldGlobal = servers.indexWhere((s) => s.id == source.$2!.id);
    int? insertion;
    for (
      var i = newIndex;
      i < remaining.length && remaining[i].$1 == source.$1;
      i++
    ) {
      if (remaining[i].$2 != null) {
        insertion = servers.indexWhere((s) => s.id == remaining[i].$2!.id);
        break;
      }
    }
    if (insertion == null) {
      for (var i = newIndex - 1; i >= 0 && remaining[i].$1 == source.$1; i--) {
        if (remaining[i].$2 != null) {
          insertion =
              servers.indexWhere((s) => s.id == remaining[i].$2!.id) + 1;
          break;
        }
      }
    }
    if (insertion != null &&
        insertion != oldGlobal &&
        insertion != oldGlobal + 1) {
      _perform(context, () => controller.reorderServers(oldGlobal, insertion!));
    }
  }

  List<GlassMenuItem<String>> _pageMenuItems(BuildContext context) => [
    GlassMenuItem(
      value: 'addAether',
      icon: Icons.add_rounded,
      label: _t('Add local Aether', 'افزودن Aether محلی'),
    ),
    GlassMenuItem(
      value: 'restart',
      icon: Icons.restart_alt_rounded,
      label: context.s('restartService'),
    ),
    GlassMenuItem(
      value: 'sort',
      icon: Icons.sort_rounded,
      label: context.s('sortByTestResults'),
    ),
    GlassMenuItem(
      value: 'tcp',
      icon: Icons.cable_rounded,
      label: context.s('testTcpDelays'),
    ),
    GlassMenuItem(
      value: 'real',
      icon: Icons.network_ping_rounded,
      label: context.s('testRealDelays'),
    ),
    GlassMenuItem(
      value: 'refresh',
      icon: Icons.sync_rounded,
      label: context.s('refresh'),
    ),
  ];

  Future<void> _handlePageAction(
    BuildContext context,
    AppController controller,
    String action,
  ) async {
    final app = ref.read(appControllerProvider).asData?.value;
    if (!context.mounted || app == null) return;
    final isPinging = app.isPinging;
    final isRefreshing = app.isRefreshing;
    switch (action) {
      case 'addAether':
        await Navigator.of(context).push(
          MaterialPageRoute<bool>(builder: (_) => const AetherProfileScreen()),
        );
      case 'restart':
        await _perform(context, controller.restartService);
      case 'sort':
        await _perform(context, controller.sortServersByTestResults);
      case 'tcp':
        if (!isPinging) await _perform(context, controller.tcpPingAll);
      case 'real':
        if (isPinging) {
          await _perform(context, controller.cancelPing);
        } else {
          await _perform(context, controller.pingAll);
        }
      case 'refresh':
        if (!isRefreshing) {
          await _perform(context, controller.refreshSubscription);
        }
    }
  }

  List<GlassMenuItem<String>> _serverMenuItems(
    BuildContext context,
    ServerInfo server,
  ) => [
    GlassMenuItem(
      value: 'select',
      icon: Icons.check_circle_outline_rounded,
      label: context.s('select'),
    ),
    GlassMenuItem(
      value: 'ping',
      icon: Icons.network_ping_rounded,
      label: context.s('testLatency'),
    ),
    GlassMenuItem(
      value: 'tcpPing',
      icon: Icons.cable_rounded,
      label: context.s('tcpPing'),
    ),
    if (server.isAether || (!server.isCustom && server.infoAllowed))
      GlassMenuItem(
        value: 'info',
        icon: Icons.info_outline_rounded,
        label: server.isAether
            ? _t('Aether settings', 'تنظیمات Aether')
            : context.s('serverInformation'),
      ),
    GlassMenuItem(
      value: 'delete',
      icon: Icons.delete_outline_rounded,
      label: context.s('delete'),
      destructive: true,
    ),
  ];

  Future<void> _handleAction(
    BuildContext context,
    AppController controller,
    ServerInfo server,
    String action,
  ) async {
    switch (action) {
      case 'select':
        await _perform(context, () => controller.selectServer(server.id));
      case 'ping':
        await _perform(context, () => controller.pingServer(server.id));
      case 'tcpPing':
        await _perform(context, () async {
          final delay = await controller.tcpPingServer(server.id);
          if (context.mounted) {
            showNiranToast(
              context,
              delay > 0
                  ? '${context.s('tcpPing')}: $delay ms'
                  : '${context.s('tcpPing')}: ${context.s('timeout')}',
              icon: Icons.network_ping_rounded,
            );
          }
        });
      case 'info':
        if (!server.isAether && (server.isCustom || !server.infoAllowed)) {
          return;
        }
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: '/server-information'),
            builder: (_) => server.isAether
                ? AetherProfileScreen(server: server)
                : ServerInformationScreen(
                    server: server,
                    controller: controller,
                  ),
          ),
        );
      case 'delete':
        final confirmed = await showNirangDialog<bool>(
          context: context,
          builder: (context) => NirangAlertDialog(
            title: Text(context.s('deleteServer')),
            content: Text('${context.s('deleteServerBody')}\n\n${server.name}'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.s('cancel')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.s('delete')),
              ),
            ],
          ),
        );
        if (confirmed == true && context.mounted) {
          setState(() => _removing.add(server.id));
          if (!MediaQuery.disableAnimationsOf(context)) {
            await Future<void>.delayed(const Duration(milliseconds: 190));
          }
          if (!mounted || !context.mounted) return;
          await _perform(context, () => controller.deleteServer(server.id));
          final current = ref.read(appControllerProvider).asData?.value;
          if (mounted &&
              current != null &&
              !current.servers.any((item) => item.id == server.id)) {
            await DesktopFeedback.show(
              sound: current.settings.soundEffects,
              style: current.settings.soundStyle,
            );
          }
          if (mounted) setState(() => _removing.remove(server.id));
        }
    }
  }
}

class _ServersGlassHeader extends StatelessWidget {
  const _ServersGlassHeader({
    required this.height,
    required this.serverCount,
    required this.menu,
  });

  final double height;
  final int serverCount;
  final Widget menu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content = SizedBox(
      key: const Key('servers-toolbar'),
      height: height,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 14, end: 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            return Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${context.s('servers')} ($serverCount)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Row(
                    key: const Key('servers-toolbar-actions'),
                    mainAxisSize: MainAxisSize.min,
                    children: [menu],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    return Listener(
      behavior: HitTestBehavior.opaque,
      child: GlassSurface(
        radius: 22,
        blur: messagesLiquidBlur,
        saturation: messagesLiquidSaturation,
        liveLiquid: true,
        child: content,
      ),
    );
  }
}

class _ServerTitle extends StatelessWidget {
  const _ServerTitle({required this.server});

  final ServerInfo server;

  @override
  Widget build(BuildContext context) => ServerNameLabel(
    server: server,
    style: DefaultTextStyle.of(context).style.copyWith(
      fontSize: (DefaultTextStyle.of(context).style.fontSize ?? 13) + 1,
    ),
  );
}

class _SelectionIndicator extends StatelessWidget {
  const _SelectionIndicator({
    required this.selected,
    required this.reducedEffects,
  });

  final bool selected;
  final bool reducedEffects;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: Duration(milliseconds: reducedEffects ? 85 : 140),
    width: 22,
    height: 22,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: selected
          ? Theme.of(context).colorScheme.primary
          : Colors.transparent,
      border: Border.all(
        width: selected ? 0 : 1.5,
        color: selected
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.outline,
      ),
    ),
    child: selected
        ? Icon(
            Icons.check_rounded,
            size: 15,
            color: Theme.of(context).colorScheme.onPrimary,
          )
        : null,
  );
}

class _Latency extends StatelessWidget {
  const _Latency({required this.server});
  final ServerInfo server;
  @override
  Widget build(BuildContext context) {
    if (server.status == 'testing') {
      return Text(
        context.s('testing'),
        style: TextStyle(color: Theme.of(context).colorScheme.primary),
      );
    }
    if (const {
      'timeout',
      'failed',
      'latencyEof',
      'latencyTls',
    }.contains(server.status)) {
      return Text(
        context.s(server.status),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
    }
    final ping = server.ping;
    if (ping == null) return const SizedBox.shrink();
    final color = ping <= 199
        ? context.semanticColors.success
        : ping <= 349
        ? context.semanticColors.warning
        : ping <= 599
        ? (Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFFF0A35A)
              : const Color(0xFFCF6B1C))
        : Theme.of(context).colorScheme.error;
    return SizedBox(
      width: 58,
      child: Text(
        '$ping ms',
        textAlign: TextAlign.end,
        style: TextStyle(color: color),
      ),
    );
  }
}

Future<void> _perform(
  BuildContext context,
  Future<void> Function() operation,
) async {
  try {
    await operation();
  } catch (error) {
    if (context.mounted) await showOperationError(context, error);
  }
}

class _ServerSectionBoundary extends DragBoundaryDelegate<Rect> {
  _ServerSectionBoundary(this.readBounds);
  final Rect Function() readBounds;
  @override
  bool isWithinBoundary(Rect object) =>
      nearestPositionWithinBoundary(object) == object;
  @override
  Rect nearestPositionWithinBoundary(Rect object) {
    final bounds = readBounds();
    final maxX = (bounds.right - object.width).clamp(
      bounds.left,
      double.infinity,
    );
    final maxY = (bounds.bottom - object.height).clamp(
      bounds.top,
      double.infinity,
    );
    return Rect.fromLTWH(
      object.left.clamp(bounds.left, maxX),
      object.top.clamp(bounds.top, maxY),
      object.width,
      object.height,
    );
  }
}
