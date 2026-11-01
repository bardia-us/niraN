import 'package:flutter/material.dart';
import '../formatters.dart';
import '../platform/native_models.dart';
import 'country_flag_badge.dart';
import 'psiphon_brand_icon.dart';

/// Configured Psiphon country wins over a name's decorative flag. Automatic
/// exit countries are used only by Home, after that connection's IP check.
class ServerNameLabel extends StatelessWidget {
  const ServerNameLabel({
    required this.server,
    this.connection,
    this.style,
    super.key,
  });
  final ServerInfo server;
  final ConnectionInfo? connection;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) {
    if (!server.isAether || !server.psiphon) {
      return CountryRemarkText(
        remark: server.name,
        fallbackCountry: server.country,
        style: style,
      );
    }
    final country = server.displayCountry(connection);
    return Row(
      textDirection: TextDirection.ltr,
      children: [
        if (country.isNotEmpty || connection != null) ...[
          CountryFlagBadge(countryCode: country, width: 25, height: 18),
          const SizedBox(width: 8),
        ],
        const PsiphonBrandIcon(size: 22),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            remarkWithoutCountryFlag(server.name),
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}
