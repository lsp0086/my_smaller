// 最小冒烟测试：验证主界面能构建并显示档位与三个真实入口。
//
// 真正的压缩/解压/校验闭环在 test/compression_test.dart（store/lzma/tar/容器/
// 策略/路径安全，纯 Dart 可在 host 运行）；zstd 原生闭环需在桌面或真机
// `flutter run` / `flutter build` 后由 zstandard 联邦插件提供原生库验证。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:my_smaller/main.dart';

void main() {
  testWidgets('CompressPage builds and shows controls', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.pump();

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('快速'), findsOneWidget);
    expect(find.text('均衡'), findsOneWidget);
    expect(find.text('极限'), findsOneWidget);
    expect(find.text('压缩文件…'), findsOneWidget);
    expect(find.text('压缩文件夹…'), findsOneWidget);
    expect(find.text('解压 .msz…'), findsOneWidget);
    expect(find.textContaining('开始'), findsWidgets);
  });
}
