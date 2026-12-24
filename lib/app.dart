import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:month_year_picker/month_year_picker.dart';
import 'core/offline/offline_status_bar.dart';
import 'core/theme/app_theme.dart';
import 'route_observer.dart';
import 'routes/app_route.dart';


class NexoraMobileApp extends StatelessWidget {
  const NexoraMobileApp({super.key});

  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      navigatorKey: navigatorKey,
      // no internet / offline payments not sent yet: a bar on top
      builder: (context, child) => OfflineStatusBar(
        navigatorKey: navigatorKey,
        child: child ?? const SizedBox.shrink(),
      ),

      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        MonthYearPickerLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      title: 'Education Mobile App',
      // GLOBAL THEME
      theme: AppTheme.lightTheme,
      initialRoute: '/',
      onGenerateRoute: AppRoutes.onGenerateRoute,
      navigatorObservers: [routeObserver],
    );
  }
}
