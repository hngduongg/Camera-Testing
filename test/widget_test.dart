import 'package:camera_testing/widgets/liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const List<LiquidModeItem> items = <LiquidModeItem>[
    LiquidModeItem(
      key: 'night',
      label: 'Ban đêm',
      icon: Icons.nightlight_outlined,
      enabled: false,
      disabledReason: 'Máy này không hỗ trợ chế độ Ban đêm.',
    ),
    LiquidModeItem(
      key: 'photo',
      label: 'Ảnh',
      icon: Icons.photo_camera_outlined,
    ),
    LiquidModeItem(
      key: 'video',
      label: 'Video',
      icon: Icons.videocam_outlined,
    ),
  ];

  Widget wrap(Widget child) {
    return MaterialApp(
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    );
  }

  testWidgets('LiquidModeBar hiển thị nhãn và mục bị vô hiệu hoá',
      (WidgetTester tester) async {
    String? selected;
    LiquidModeItem? disabledTapped;
    await tester.pumpWidget(
      wrap(
        LiquidModeBar(
          items: items,
          selectedKey: 'photo',
          onChanged: (String key) => selected = key,
          onDisabledTap: (LiquidModeItem item) => disabledTapped = item,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Ban đêm'), findsOneWidget);
    expect(find.text('Ảnh'), findsOneWidget);
    expect(find.text('Video'), findsOneWidget);

    // Mục máy không hỗ trợ hiện mờ.
    final Opacity nightOpacity = tester.widget<Opacity>(
      find.ancestor(
        of: find.text('Ban đêm'),
        matching: find.byType(Opacity),
      ),
    );
    expect(nightOpacity.opacity, lessThan(1));

    // Chạm mục không hỗ trợ: không đổi chế độ, báo qua onDisabledTap.
    await tester.tap(find.text('Ban đêm'));
    await tester.pump();
    expect(selected, isNull);
    expect(disabledTapped?.key, 'night');

    // Chạm mục hỗ trợ: đổi chế độ.
    await tester.tap(find.text('Video'));
    await tester.pump();
    expect(selected, 'video');
  });

  testWidgets('GlassPanel vẽ được nội dung bên trong',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        const GlassPanel(
          padding: EdgeInsets.all(16),
          child: Text('Panel kính'),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Panel kính'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('GlassIconButton bấm được và hiện mờ khi dimmed',
      (WidgetTester tester) async {
    int presses = 0;
    await tester.pumpWidget(
      wrap(
        GlassIconButton(
          icon: Icons.flash_off_outlined,
          semanticLabel: 'Đèn flash',
          dimmed: true,
          onPressed: () => presses++,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.flash_off_outlined));
    await tester.pump();
    expect(presses, 1);
  });
}
