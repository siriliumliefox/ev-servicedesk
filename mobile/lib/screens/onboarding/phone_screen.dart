// Онбординг, шаг 1: телефон → запрос SMS-кода (POST /auth/phone/request-code).
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../data/repository.dart';
import '../../theme/app_theme.dart';
import '../../ui/demo_panel.dart';
import '../../ui/format.dart';
import '../../ui/states.dart';
import 'code_screen.dart';

class PhoneScreen extends StatefulWidget {
  const PhoneScreen({super.key});

  @override
  State<PhoneScreen> createState() => _PhoneScreenState();
}

class _PhoneScreenState extends State<PhoneScreen> {
  final _controller = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // Сессию завершил сервер: refresh отклонён (блокировка, отзыв согласия, повтор использованного токена).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final notice = mounted ? AppScope.read(context).takeNotice() : null;
      if (notice != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(notice)));
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Беларусь: +375 и 9 цифр (код оператора + номер). «375…» и «80…» из 9 цифр — номер, набранный с кодом и
  /// не дописанный до конца: такого кода оператора нет.
  String? get _phone {
    final digits = belarusSubscriberDigits(_controller.text);
    final complete = digits.length == 9 && !digits.startsWith('375') && !digits.startsWith('80');
    return complete ? '+375$digits' : null;
  }

  Future<void> _submit() async {
    final phone = _phone;
    if (phone == null) {
      setState(() => _error = 'Введите 9 цифр номера, например 29 123-45-67');
      return;
    }
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final ttl = await AppScope.read(context).repository.requestCode(phone);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => CodeScreen(phone: phone, ttlSeconds: ttl),
      ));
    } on ApiException catch (e) {
      // Номер не обслуживается, лимит запросов, SMS недоступны — у поля телефона.
      if (mounted) setState(() => _error = e.message);
    } on Exception catch (e) {
      if (mounted) showErrorSnack(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.evColors;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(actions: const [DemoButton()]),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(EvSpace.s6),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                width: EvSpace.s16,
                height: EvSpace.s16,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.primary,
                  borderRadius: const BorderRadius.all(Radius.circular(EvRadius.lg)),
                ),
                child: Icon(Icons.electric_car, size: EvSpace.s10, color: c.onPrimary),
              ),
            ),
            const SizedBox(height: EvSpace.s6),
            Text('Цифровой паспорт автомобиля', style: text.headlineMedium),
            const SizedBox(height: EvSpace.s2),
            Text(
              'Статус агрегатов, история ТО, обучение и поддержка ETS AUTO в одном приложении.',
              style: text.bodyLarge?.copyWith(color: c.fgMuted),
            ),
            const SizedBox(height: EvSpace.s8),
            TextField(
              key: const Key('phone'),
              controller: _controller,
              keyboardType: TextInputType.phone,
              autofillHints: const [AutofillHints.telephoneNumberNational],
              // Номер с кодом страны (вставка, автозаполнение) не обрезается до чужого «+375 37 5…» (M1).
              inputFormatters: [_SubscriberDigitsFormatter()],
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Номер телефона',
                prefixText: '+375 ',
                hintText: '29 123 45 67',
                errorText: _error,
                helperText: 'Пришлём SMS с кодом для входа или регистрации',
                // Подсказка и ошибка переносятся, а не обрезаются многоточием на узких экранах (глава 9).
                helperMaxLines: 3,
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: EvSpace.s6),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: _busy ? const ButtonProgress() : const Text('Получить код'),
            ),
          ],
        ),
      ),
    );
  }
}

/// В поле — только 9 цифр абонента: «+», «375» или «80» в начале, пробелы, скобки и дефисы убираются.
class _SubscriberDigitsFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = belarusSubscriberDigits(newValue.text);
    if (digits == newValue.text) return newValue;
    return TextEditingValue(text: digits, selection: TextSelection.collapsed(offset: digits.length));
  }
}
