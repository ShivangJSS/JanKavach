import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/localization/app_localizations.dart';
import '../../data/models/support_center_model.dart';
import '../../data/repository/support_center_repository.dart';

class SupportScreen extends StatefulWidget {
  final SupportCenterRepository? repository;
  final Future<bool> Function(Uri uri)? uriLauncher;
  final bool isActive;

  const SupportScreen({
    super.key,
    this.repository,
    this.uriLauncher,
    this.isActive = true,
  });

  @override
  State<SupportScreen> createState() => SupportScreenState();
}

class SupportScreenState extends State<SupportScreen> {
  static const Color green = Color(0xFF08683C);
  static const Color brightGreen = Color(0xFF0D874E);
  static const Color darkGreen = Color(0xFF06452D);

  late final SupportCenterRepository _repository;

  SupportCenterModel? _contact;
  bool _isLoading = false;
  bool _isShowingCached = false;
  bool _isAuthError = false;
  bool _isNetworkError = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _repository = widget.repository ?? SupportCenterRepository();
    if (widget.isActive) {
      refreshSupportContact();
    }
  }

  @override
  void didUpdateWidget(covariant SupportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      refreshSupportContact();
    }
  }

  Future<void> refreshSupportContact() async {
    if (_isLoading) return;
    if (!mounted) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _isAuthError = false;
      _isNetworkError = false;
    });

    try {
      final fresh = await _repository.fetchSupportCenter();
      if (!mounted) return;
      setState(() {
        _contact = fresh;
        _isLoading = false;
        _isShowingCached = false;
        _errorMessage = null;
        _isAuthError = false;
        _isNetworkError = false;
      });
    } on SupportCenterException catch (e) {
      final cached = e.isAuthError
          ? null
          : await _repository.getCachedSupportCenter();
      if (!mounted) return;
      setState(() {
        if (cached != null && cached.hasAnyContact) {
          _contact = cached;
          _isShowingCached = true;
        } else {
          _isShowingCached = false;
        }
        _isLoading = false;
        _isAuthError = e.isAuthError;
        _isNetworkError = e.isNetworkError;
        _errorMessage = e.message;
      });
    } catch (_) {
      final cached = await _repository.getCachedSupportCenter();
      if (!mounted) return;
      setState(() {
        if (cached != null && cached.hasAnyContact) {
          _contact = cached;
          _isShowingCached = true;
        } else {
          _isShowingCached = false;
        }
        _isLoading = false;
        _isAuthError = false;
        _isNetworkError = false;
        _errorMessage = context.tr('support.load_error');
      });
    }
  }

  Future<bool> _launchExternalUri(Uri uri) async {
    final customLauncher = widget.uriLauncher;
    if (customLauncher != null) {
      return customLauncher(uri);
    }
    return launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _callSupport(BuildContext context, SupportCenterModel contact) async {
    final dialNumber = contact.dialableNumber;
    if (dialNumber.isEmpty) return;

    final uri = Uri(scheme: 'tel', path: dialNumber);
    try {
      final launched = await _launchExternalUri(uri);
      if (!launched && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('support.dialer_error'))),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('support.dialer_error'))),
        );
      }
    }
  }

  Future<void> _emailSupport(BuildContext context, SupportCenterModel contact) async {
    final email = contact.email.trim();
    if (email.isEmpty) return;

    final uri = Uri(scheme: 'mailto', path: email);
    try {
      final launched = await _launchExternalUri(uri);
      if (!launched && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('support.email_error'))),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('support.email_error'))),
        );
      }
    }
  }

  Future<void> _copyValue(
    BuildContext context, {
    required String value,
    required String messageKey,
  }) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;

    await Clipboard.setData(ClipboardData(text: trimmed));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.tr(messageKey)),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  String _resolveErrorDisplayText(BuildContext context) {
    if (_isAuthError) {
      return context.tr('support.auth_error');
    }
    if (_isShowingCached && _isNetworkError) {
      return context.tr('support.offline_fallback_msg');
    }
    final customMsg = _errorMessage?.trim();
    if (customMsg != null && customMsg.isNotEmpty) {
      return customMsg;
    }
    return context.tr('support.load_error');
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFFF4F7F5),
      child: RefreshIndicator(
        onRefresh: refreshSupportContact,
        color: green,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
          children: [
            _buildHeaderBanner(context),
            const SizedBox(height: 14),
            _buildPartnerContactCard(context),
            const SizedBox(height: 14),
            _buildHelpTopicsCard(context),
          ],
        ),
      ),
    );
  }

  Widget _buildHeaderBanner(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFFD9EDFF),
            Color(0xFFF3F9FF),
            Color(0xFFE3F2FF),
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF9ACBFF), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0B62D6).withValues(alpha: 0.12),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 24,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withValues(alpha: 0.7),
                        Colors.white.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF339DFF), Color(0xFF0B62D6)],
                      ),
                      borderRadius: BorderRadius.circular(13),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF0B62D6).withValues(alpha: 0.28),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.support_agent_rounded,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr('support.title'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF0F2D54),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          context.tr('support.subtitle'),
                          style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            color: Color(0xFF334E6E),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPartnerContactCard(BuildContext context) {
    final contact = _contact;
    final badgeText = _isShowingCached
        ? context.tr('support.offline_cached_badge')
        : context.tr('support.official_badge');

    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFFD6FCE5),
            Color(0xFFF4FFF9),
            Color(0xFFC4FBD9),
          ],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF6CE29D), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0B8A54).withValues(alpha: 0.16),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 26,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.white.withValues(alpha: 0.72),
                        Colors.white.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF17A864), green],
                          ),
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: green.withValues(alpha: 0.28),
                              blurRadius: 7,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.phone_in_talk_rounded,
                          color: Colors.white,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.tr('support.partner_title'),
                              style: const TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w800,
                                color: darkGreen,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              context.tr('support.partner_org'),
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: Color(0xFF3E5E4F),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _isShowingCached
                                ? const Color(0xFFF5B759)
                                : const Color(0xFF6CE29D),
                            width: 0.9,
                          ),
                        ),
                        child: Text(
                          badgeText,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: _isShowingCached
                                ? const Color(0xFF9E5A00)
                                : const Color(0xFF0B8A54),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_isLoading && contact != null) ...[
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: const LinearProgressIndicator(
                        minHeight: 3,
                        color: green,
                        backgroundColor: Color(0xFFC4FBD9),
                      ),
                    ),
                  ],
                  if (_errorMessage != null && contact != null) ...[
                    const SizedBox(height: 12),
                    _buildInlineNoticeBanner(context),
                  ],
                  const SizedBox(height: 14),
                  if (_isLoading && contact == null)
                    _buildLoadingState(context)
                  else if (contact == null)
                    _buildEmptyErrorState(context)
                  else ...[
                    _buildMobileSection(context, contact),
                    const SizedBox(height: 12),
                    _buildEmailSection(context, contact),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Icon(
                        Icons.schedule_rounded,
                        size: 14,
                        color: Color(0xFF0B8A54),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          context.tr('support.working_hours'),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF285741),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoadingState(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 24),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFFB5ECCD),
          width: 1,
        ),
      ),
      child: Column(
        children: [
          const SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 2.8,
              color: green,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.tr('support.loading_msg'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Color(0xFF3E5E4F),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyErrorState(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.95),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFFF3B4AC),
          width: 1,
        ),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: Color(0xFFB42318),
            size: 28,
          ),
          const SizedBox(height: 8),
          Text(
            _resolveErrorDisplayText(context),
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              height: 1.35,
              fontWeight: FontWeight.w600,
              color: Color(0xFF7A271A),
            ),
          ),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: refreshSupportContact,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(context.tr('support.retry')),
            style: ElevatedButton.styleFrom(
              backgroundColor: green,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineNoticeBanner(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E6),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFF5C96B), width: 0.9),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.wifi_off_rounded,
            size: 16,
            color: Color(0xFF9E5A00),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _resolveErrorDisplayText(context),
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.3,
                fontWeight: FontWeight.w600,
                color: Color(0xFF7A4500),
              ),
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            onPressed: _isLoading ? null : refreshSupportContact,
            style: TextButton.styleFrom(
              foregroundColor: green,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              context.tr('support.retry'),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileSection(BuildContext context, SupportCenterModel contact) {
    final hasMobile = contact.hasMobile;
    final displayMobile =
        hasMobile ? contact.mobileNumber : context.tr('support.not_available');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: const Color(0xFFB5ECCD),
              width: 1,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('support.mobile_label'),
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF5A6D63),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      displayMobile,
                      style: TextStyle(
                        fontSize: hasMobile ? 18.5 : 14.5,
                        fontWeight:
                            hasMobile ? FontWeight.w800 : FontWeight.w600,
                        letterSpacing: hasMobile ? 0.4 : 0,
                        color: hasMobile ? darkGreen : const Color(0xFF6B7D73),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: hasMobile
                    ? () => _copyValue(
                          context,
                          value: contact.mobileNumber,
                          messageKey: 'support.copied_msg',
                        )
                    : null,
                tooltip: context.tr('support.copy_number'),
                icon: Icon(
                  Icons.copy_rounded,
                  color: hasMobile ? green : const Color(0xFF9AB2A4),
                  size: 20,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Container(
                height: 44,
                decoration: BoxDecoration(
                  gradient: hasMobile
                      ? const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [brightGreen, green, darkGreen],
                        )
                      : null,
                  color: hasMobile ? null : const Color(0xFFC8DCD1),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: hasMobile
                      ? [
                          BoxShadow(
                            color: green.withValues(alpha: 0.28),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ]
                      : null,
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: hasMobile
                        ? () => _callSupport(context, contact)
                        : null,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.call_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 7),
                        Text(
                          context.tr('support.call_now'),
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 44,
                child: OutlinedButton.icon(
                  onPressed: hasMobile
                      ? () => _copyValue(
                            context,
                            value: contact.mobileNumber,
                            messageKey: 'support.copied_msg',
                          )
                      : null,
                  icon: Icon(
                    Icons.content_copy_rounded,
                    size: 17,
                    color: hasMobile ? green : const Color(0xFF9AB2A4),
                  ),
                  label: Text(
                    context.tr('support.copy_number'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: hasMobile ? darkGreen : const Color(0xFF7D9287),
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: 0.92),
                    side: BorderSide(
                      color: hasMobile
                          ? const Color(0xFF5DC88E)
                          : const Color(0xFFBDD8C9),
                      width: 1.2,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildEmailSection(BuildContext context, SupportCenterModel contact) {
    final hasEmail = contact.hasEmail;
    final displayEmail =
        hasEmail ? contact.email : context.tr('support.not_available');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: const Color(0xFFB5ECCD),
              width: 1,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('support.email_label'),
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF5A6D63),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      displayEmail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: hasEmail ? 15.5 : 14.5,
                        fontWeight:
                            hasEmail ? FontWeight.w700 : FontWeight.w600,
                        color: hasEmail ? darkGreen : const Color(0xFF6B7D73),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: hasEmail
                    ? () => _copyValue(
                          context,
                          value: contact.email,
                          messageKey: 'support.email_copied_msg',
                        )
                    : null,
                tooltip: context.tr('support.copy_email'),
                icon: Icon(
                  Icons.copy_rounded,
                  color: hasEmail ? green : const Color(0xFF9AB2A4),
                  size: 20,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Container(
                height: 44,
                decoration: BoxDecoration(
                  gradient: hasEmail
                      ? const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [brightGreen, green, darkGreen],
                        )
                      : null,
                  color: hasEmail ? null : const Color(0xFFC8DCD1),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: hasEmail
                      ? [
                          BoxShadow(
                            color: green.withValues(alpha: 0.28),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ]
                      : null,
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: hasEmail
                        ? () => _emailSupport(context, contact)
                        : null,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.email_outlined,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 7),
                        Text(
                          context.tr('support.email_now'),
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 44,
                child: OutlinedButton.icon(
                  onPressed: hasEmail
                      ? () => _copyValue(
                            context,
                            value: contact.email,
                            messageKey: 'support.email_copied_msg',
                          )
                      : null,
                  icon: Icon(
                    Icons.content_copy_rounded,
                    size: 17,
                    color: hasEmail ? green : const Color(0xFF9AB2A4),
                  ),
                  label: Text(
                    context.tr('support.copy_email'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: hasEmail ? darkGreen : const Color(0xFF7D9287),
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white.withValues(alpha: 0.92),
                    side: BorderSide(
                      color: hasEmail
                          ? const Color(0xFF5DC88E)
                          : const Color(0xFFBDD8C9),
                      width: 1.2,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildHelpTopicsCard(BuildContext context) {
    final topics = [
      context.tr('support.topic_account'),
      context.tr('support.topic_sync'),
      context.tr('support.topic_schemes'),
    ];

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFD5E6DC), width: 1.1),
        boxShadow: [
          BoxShadow(
            color: darkGreen.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: green,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr('support.help_topics_title'),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: darkGreen,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...topics.map(
            (topic) => Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 5),
                    child: Icon(
                      Icons.circle,
                      size: 6,
                      color: Color(0xFF17A864),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      topic,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: Color(0xFF45574E),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
