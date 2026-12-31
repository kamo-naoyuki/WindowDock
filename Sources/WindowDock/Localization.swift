import Foundation
import WindowDockCore

/// UI strings are keyed by their Japanese text (the source language).
/// The language follows the OS preferred-language list; unsupported languages fall back to English.
enum Localization {
    enum Language: Int {
        case en = 0, zh, ko, es

        var uiLanguage: UILanguage {
            switch self {
            case .en: .en
            case .zh: .zh
            case .ko: .ko
            case .es: .es
            }
        }
    }

    static let current = resolve(
        choice: ApplicationLanguageSettings().choice, preferredLanguages: Locale.preferredLanguages
    )

    static func resolve(choice: ApplicationLanguageChoice, preferredLanguages: [String]) -> Language? {
        switch UILanguage.resolve(preferred: preferredLanguages, languageOverride: choice.languageOverride) {
        case .ja: return nil
        case .en: return .en
        case .zh: return .zh
        case .ko: return .ko
        case .es: return .es
        }
    }
}

/// Returns the localized string for a Japanese key, formatting with `args` (%@ / %d) when given.
func L(_ key: String, _ args: CVarArg...) -> String {
    var text = key
    if let language = Localization.current, let row = translations[key] {
        text = row[language.rawValue]
    }
    return args.isEmpty ? text : String(format: text, arguments: args)
}

// Order: en, zh-Hans, ko, es
private let translations: [String: [String]] = [
    "タブを移動できませんでした。移動先と対象ウィンドウを確認してください。": [
        "Could not move the tab. Check the destination and target window.",
        "无法移动标签页。请检查目标工作区和窗口。",
        "탭을 이동하지 못했습니다. 이동 대상과 창을 확인하세요.",
        "No se pudo mover la pestaña. Compruebe el destino y la ventana.",
    ],
    "タブを固定": ["Pin Tab", "固定标签页", "탭 고정", "Fijar pestaña"],
    "タブ名を変更…": ["Rename Tab…", "重命名标签页…", "탭 이름 변경…", "Renombrar pestaña…"],
    "このタブを選択": ["Select This Tab", "选择此标签页", "이 탭 선택", "Seleccionar esta pestaña"],
    "前のページ": ["Previous Page", "上一页", "이전 페이지", "Página anterior"],
    "次のページ": ["Next Page", "下一页", "다음 페이지", "Página siguiente"],
    "タブ名を変更": ["Rename Tab", "重命名标签页", "탭 이름 변경", "Renombrar pestaña"],
    "ウィンドウ名に戻す": ["Use Window Title", "使用窗口标题", "창 제목 사용", "Usar el título de la ventana"],
    "空欄で保存するとウィンドウ名に戻ります。": [
        "Leave blank to use the window title.", "留空以使用窗口标题。",
        "비워 두고 저장하면 창 제목을 사용합니다.", "Deja el campo en blanco para usar el título de la ventana.",
    ],
    "タブ固定中": ["Pinned tab", "已固定标签页", "고정된 탭", "Pestaña fijada"],
    "タブを並べ替え": ["Sort Tabs", "排序标签页", "탭 정렬", "Ordenar pestañas"],
    "アプリ名順": ["By App Name", "按应用名称", "앱 이름순", "Por nombre de app"],
    "ウィンドウ名順": ["By Window Title", "按窗口标题", "창 제목순", "Por título de ventana"],
    "%@に失敗しました（Accessibility: %d）。権限や対象アプリの状態を確認してください。": [
        "%@ failed (Accessibility: %d). Check the permission and the state of the target app.",
        "%@失败（Accessibility：%d）。请检查权限和目标应用的状态。",
        "%@ 실패(Accessibility: %d). 권한과 대상 앱의 상태를 확인하세요.",
        "Error en %@ (Accessibility: %d). Compruebe el permiso y el estado de la app.",
    ],
    "%@の取得": ["getting %@", "获取%@", "%@ 가져오기", "obtener %@"],
    "%@の変更": ["changing %@", "更改%@", "%@ 변경", "cambiar %@"],
    "%@の操作（このウィンドウは非対応）": [
        "performing %@ (unsupported by this window)", "执行%@（此窗口不支持）",
        "%@ 실행(이 창은 지원하지 않음)", "ejecutar %@ (no compatible con esta ventana)",
    ],
    "ウィンドウ位置の取得": ["getting the window position", "获取窗口位置", "창 위치 가져오기", "obtener la posición de la ventana"],
    "ウィンドウ位置の変換": ["converting the window position", "转换窗口位置", "창 위치 변환", "convertir la posición de la ventana"],
    "ウィンドウサイズの変換": ["converting the window size", "转换窗口大小", "창 크기 변환", "convertir el tamaño de la ventana"],
    "拡張UI状態の取得": [
        "getting the Enhanced UI state",
        "获取增强 UI 状态",
        "향상된 UI 상태 가져오기",
        "obtener el estado de interfaz de usuario mejorada"
    ],
    "拡張UI状態の変更": [
        "changing the Enhanced UI state",
        "更改增强 UI 状态",
        "향상된 UI 상태 변경",
        "cambiar el estado de interfaz de usuario mejorada"
    ],
    "対象アプリの取得": ["getting the target app", "获取目标应用", "대상 앱 가져오기", "obtener la app de destino"],
    "最小化状態の取得": ["getting the minimized state", "获取最小化状态", "최소화 상태 가져오기", "obtener el estado minimizado"],
    "ウィンドウの前面表示": ["bringing the window to front", "将窗口置于前台", "창을 맨 앞으로 가져오기", "traer la ventana al frente"],
    "名称未設定": ["Untitled", "未命名", "제목 없음", "Sin título"],
    "移動中ウィンドウの検出": ["detecting the dragged window", "检测被拖动的窗口", "이동 중인 창 감지", "detectar la ventana arrastrada"],
    "移動したウィンドウのアプリの取得": [
        "getting the app of the dragged window", "获取被拖动窗口的应用", "이동한 창의 앱 가져오기",
        "obtener la app de la ventana arrastrada",
    ],
    "移動したウィンドウの一覧取得": [
        "listing the dragged app's windows", "获取被拖动应用的窗口列表", "이동한 앱의 창 목록 가져오기",
        "listar las ventanas de la app arrastrada",
    ],
    "移動した通常ウィンドウの特定（「＋」から追加してください）": [
        "identifying the dragged regular window (add it with \"+\" instead)", "识别被拖动的普通窗口（请改用“+”添加）",
        "이동한 일반 창 식별(\"+\"로 추가하세요)", "identificar la ventana arrastrada (añádala con «+»)",
    ],
    "タイトルの取得": ["getting the title", "获取标题", "제목 가져오기", "obtener el título"],
    "ウィンドウ一覧の変換": ["converting the window list", "转换窗口列表", "창 목록 변환", "convertir la lista de ventanas"],

    "アップデートを確認…": ["Check for Updates…", "检查更新…", "업데이트 확인…", "Buscar actualizaciones…"],
    "新機能": ["What’s New", "新功能", "새로운 기능", "Novedades"],
    "新機能…": ["What’s New…", "新功能…", "새로운 기능…", "Novedades…"],
    "次のバージョン": ["Next Version", "下一版本", "다음 버전", "Próxima versión"],
    "更新後に新機能を表示する": [
        "Show What’s New after updates", "更新后显示新功能", "업데이트 후 새로운 기능 표시",
        "Mostrar las novedades después de actualizar",
    ],
    "アップデートを自動的に確認する": [
        "Check for updates automatically", "自动检查更新", "업데이트 자동 확인", "Buscar actualizaciones automáticamente",
    ],
    "アップデートを自動でダウンロードしてインストールする": [
        "Automatically download and install updates", "自动下载并安装更新", "업데이트 자동 다운로드 및 설치",
        "Descargar e instalar actualizaciones automáticamente",
    ],
    "ログイン時にWindowDockを開く": [
        "Open WindowDock at login", "登录时打开 WindowDock", "로그인 시 WindowDock 열기", "Abrir WindowDock al iniciar sesión",
    ],
    "ログイン項目を変更できませんでした": [
        "Could not change the login item", "无法更改登录项", "로그인 항목을 변경할 수 없습니다",
        "No se pudo cambiar el elemento de inicio de sesión",
    ],
    "ログイン項目の許可が必要です": [
        "Login item approval required", "需要批准登录项", "로그인 항목 승인 필요",
        "Se requiere aprobar el elemento de inicio de sesión",
    ],
    "システム設定の「一般」→「ログイン項目」でWindowDockを有効にしてください。": [
        "Enable WindowDock in System Settings → General → Login Items.",
        "请在“系统设置”→“通用”→“登录项”中启用 WindowDock。",
        "시스템 설정 → 일반 → 로그인 항목에서 WindowDock을 활성화하세요.",
        "Activa WindowDock en Ajustes del Sistema → General → Ítems de inicio.",
    ],
    "起動時の復元": ["Restore on Launch", "启动时恢复", "시작 시 복원", "Restaurar al iniciar"],
    "毎回確認する": ["Ask every time", "每次询问", "매번 확인", "Preguntar cada vez"],
    "前回のウィンドウに一致するものを自動で復元する": [
        "Automatically restore matching windows", "自动恢复匹配的窗口", "일치하는 창 자동 복원",
        "Restaurar automáticamente las ventanas coincidentes",
    ],
    "タブにカーソルを合わせるとプレビューを表示する": [
        "Show a preview when hovering over a tab", "悬停在标签页上时显示预览", "탭에 마우스를 올리면 미리보기 표시",
        "Mostrar una vista previa al pasar el cursor sobre una pestaña",
    ],
    "タブのプレビューを表示するまでの秒数": [
        "Tab Preview Delay (Seconds)", "标签页预览延迟（秒）", "탭 미리보기 지연(초)", "Demora de vista previa (segundos)",
    ],
    "ホバー時にタブが切り替わるまでの秒数": [
        "Tab Hover Switch Delay (Seconds)", "悬停切换标签页的延迟（秒）", "탭 호버 전환 지연(초)",
        "Demora para cambiar de pestaña al pasar el cursor (segundos)",
    ],
    "スクロールでタブを切り替える": [
        "Switch Tabs on Scroll", "滚动切换标签页", "스크롤로 탭 전환", "Cambiar de pestaña al desplazarse",
    ],
    "新しいワークスペースのタブバー位置": [
        "Default Tab Bar Position for New Workspaces", "新工作区的标签栏位置", "새 워크스페이스의 탭 표시줄 위치",
        "Posición de la barra de pestañas para espacios de trabajo nuevos",
    ],
    "新しいタブの追加位置": [
        "New Tab Position", "新标签页位置", "새 탭 위치", "Posición de las nuevas pestañas",
    ],
    "タブバーの末尾": [
        "At the End", "末尾", "맨 끝", "Al final",
    ],
    "自動で隠したタブバーを表示するまでの秒数": [
        "Auto-Hidden Tab Bar Reveal Delay (Seconds)", "自动隐藏标签栏的显示延迟（秒）",
        "자동 숨김 탭 표시줄 표시 지연(초)", "Demora para mostrar la barra de pestañas oculta automáticamente (segundos)",
    ],
    "縦タブバーの幅（ポイント）": [
        "Vertical Tab Bar Width (Points)", "竖向标签栏宽度（点）", "세로 탭 표시줄 너비(포인트)",
        "Ancho de la barra vertical de pestañas (puntos)",
    ],
    "120〜360ポイントで設定できます。空欄で保存すると既定値 %@ ポイントに戻ります。": [
        "Choose 120–360 points. Leave blank to restore the default of %@ points.",
        "可设置为 120–360 点。留空保存可恢复默认值 %@ 点。",
        "120~360포인트로 설정할 수 있습니다. 비워 두고 저장하면 기본값 %@포인트로 돌아갑니다.",
        "Elige entre 120 y 360 puntos. Déjalo vacío para volver al valor predeterminado de %@ puntos.",
    ],
    "120〜360の整数で入力してください。": [
        "Enter a whole number from 120 to 360.", "请输入 120 到 360 之间的整数。",
        "120~360 사이의 정수를 입력하세요.", "Introduce un número entero entre 120 y 360.",
    ],
    "選択中のタブの右": [
        "After the Selected Tab", "当前标签页之后", "선택한 탭 다음", "Después de la pestaña seleccionada",
    ],
    "アプリの言語": ["App Language", "应用语言", "앱 언어", "Idioma de la aplicación"],
    "システムの言語に従う": [
        "Follow System Language", "跟随系统语言", "시스템 언어 따르기", "Seguir el idioma del sistema",
    ],
    "言語設定を保存しました": [
        "Language preference saved", "语言偏好已保存", "언어 설정 저장됨", "Preferencia de idioma guardada",
    ],
    "WindowDockを終了して再度開くと反映されます。": [
        "Quit and reopen WindowDock to apply this change.",
        "退出并重新打开 WindowDock 以应用此更改。",
        "WindowDock을 종료한 후 다시 열면 적용됩니다.",
        "Cierra y vuelve a abrir WindowDock para aplicar este cambio.",
    ],
    "ワークスペースを画面端にスナップする": [
        "Snap Workspace to Screen Edges", "将工作区吸附到屏幕边缘", "워크스페이스를 화면 가장자리에 맞추기",
        "Ajustar el espacio de trabajo a los bordes de la pantalla",
    ],
    "ペインの境界をダブルクリックして均等にする": [
        "Double-Click Pane Dividers to Equalize Panes", "双击窗格分隔线使窗格等分",
        "패널 경계를 두 번 클릭하여 패널 크기 균등하게 하기",
        "Hacer doble clic en los divisores para igualar los paneles",
    ],
    "音声を再生中のタブにスピーカーを表示する": [
        "Show Speaker on Tabs Playing Audio", "在正在播放音频的标签页上显示扬声器",
        "오디오 재생 중인 탭에 스피커 표시", "Mostrar un altavoz en las pestañas que reproducen audio",
    ],
    "ペインの境界の幅（ポイント）": [
        "Pane Divider Width (Points)", "窗格分隔线宽度（点）", "패널 경계 너비(포인트)",
        "Ancho de los divisores de paneles (puntos)",
    ],
    "2〜32ポイントで設定できます。空欄で保存すると既定値 %@ ポイントに戻ります。": [
        "Choose 2–32 points. Leave blank to restore the default of %@ points.",
        "可设置为 2–32 点。留空保存可恢复默认值 %@ 点。",
        "2~32포인트로 설정할 수 있습니다. 비워 두고 저장하면 기본값 %@포인트로 돌아갑니다.",
        "Elige entre 2 y 32 puntos. Déjalo vacío para volver al valor predeterminado de %@ puntos.",
    ],
    "2〜32の整数で入力してください。": [
        "Enter a whole number from 2 to 32.", "请输入 2 到 32 之间的整数。",
        "2~32 사이의 정수를 입력하세요.", "Introduce un número entero entre 2 y 32.",
    ],
    "0〜3秒で設定できます。空欄で保存すると既定値 %@ 秒に戻ります。": [
        "Enter 0–3 seconds. Leave blank to restore the default of %@ seconds.",
        "请输入 0–3 秒。留空保存可恢复默认值 %@ 秒。",
        "0~3초로 설정할 수 있습니다. 비워 두고 저장하면 기본값 %@초로 돌아갑니다.",
        "Indica entre 0 y 3 segundos. Déjalo vacío para volver al valor predeterminado de %@ segundos.",
    ],
    "0〜3秒の範囲で入力してください。": [
        "Enter a value between 0 and 3 seconds.", "请输入 0 到 3 秒之间的值。",
        "0~3초 사이의 값을 입력하세요.", "Introduce un valor entre 0 y 3 segundos.",
    ],
    "設定": ["Settings", "设置", "설정", "Ajustes"],
    "キーボードショートカット…": [
        "Keyboard Shortcuts…", "键盘快捷键…", "키보드 단축키…", "Atajos de teclado…",
    ],
    "キーボードショートカット": [
        "Keyboard Shortcuts", "键盘快捷键", "키보드 단축키", "Atajos de teclado",
    ],
    "各操作のショートカットをオン／オフし、入力欄をクリックしてキーを変更できます。": [
        "Turn shortcuts on or off, then click a field and press a key to change it.",
        "可开启或关闭快捷键，点按输入框并按下按键即可更改。",
        "단축키를 켜거나 끄고, 입력란을 클릭한 다음 키를 눌러 변경할 수 있습니다.",
        "Activa o desactiva los atajos y haz clic en un campo para pulsar una tecla nueva.",
    ],
    "Control+Shiftを押して隠れたタブバーを表示": [
        "Show the hidden tab bar while holding Control+Shift",
        "按住 Control+Shift 显示隐藏的标签栏",
        "Control+Shift를 누르고 있는 동안 숨겨진 탭 막대 표시",
        "Mostrar la barra oculta al mantener Control+Shift",
    ],
    "押し続けると他のタブのサムネイルを表示": [
        "Keep holding to show thumbnails of other tabs",
        "持续按住以显示其他标签的缩略图",
        "계속 누르고 있으면 다른 탭의 미리보기 표시",
        "Mantener pulsado para ver miniaturas de otras pestañas",
    ],
    "表示までの秒数": ["Delay (seconds)", "显示前的秒数", "표시까지의 초", "Segundos de espera"],
    "デフォルトに戻す": ["Restore Defaults", "恢复默认设置", "기본값으로 복원", "Restaurar valores por omisión"],
    "キーを押してください…": ["Press a key…", "请按下按键…", "키를 누르세요…", "Pulsa una tecla…"],
    "このキーは「%@」に割り当て済みです。": [
        "This key is already assigned to “%@”.", "此按键已分配给“%@”。",
        "이 키는 이미 '%@'에 할당되어 있습니다.", "Esta tecla ya está asignada a «%@».",
    ],
    "このキーの組み合わせは使用できません。修飾キーを含む別のキーを選んでください。": [
        "This key combination can’t be used. Choose another key with a modifier.",
        "无法使用此快捷键组合。请选择其他带修饰键的按键。",
        "이 키 조합은 사용할 수 없습니다. 수정 키가 포함된 다른 키를 선택하세요.",
        "No se puede usar esta combinación. Elige otra tecla con un modificador.",
    ],
    "ショートカット設定を保存できませんでした: %@": [
        "Could not save keyboard shortcuts: %@",
        "无法保存键盘快捷键：%@",
        "키보드 단축키를 저장하지 못했습니다: %@",
        "No se pudieron guardar los atajos de teclado: %@",
    ],
    "タブをワークスペースの外にドロップしたとき": [
        "When dropping a tab outside a workspace", "将标签页拖放到工作区外时",
        "탭을 작업 공간 밖에 놓을 때", "Al soltar una pestaña fuera de un espacio de trabajo",
    ],
    "ワークスペースを作成": ["Create Workspace", "创建工作区", "작업 공간 생성", "Crear espacio de trabajo"],
    "何もしない": ["Do Nothing", "不执行任何操作", "아무것도 하지 않기", "No hacer nada"],
    "タブの「×」ボタンを押したとき": [
        "When clicking a tab’s × button", "点击标签页的 × 按钮时", "탭의 × 버튼을 누를 때",
        "Al pulsar el botón × de una pestaña",
    ],
    "Control+Tabでワークスペースのタブを切り替える": [
        "Use Control+Tab to switch workspace tabs", "使用 Control+Tab 切换工作区标签页",
        "Control+Tab으로 작업 공간 탭 전환", "Usar Control+Tab para cambiar entre pestañas del espacio de trabajo",
    ],
    "ウィンドウをドラッグしてワークスペースに追加する": [
        "Add windows to a workspace by dragging", "通过拖动窗口将其添加到工作区",
        "창을 드래그하여 작업 공간에 추가", "Añadir ventanas al espacio de trabajo arrastrándolas",
    ],
    "ウィンドウを直接動かしたとき": [
        "When moving a window directly", "直接移动窗口时", "창을 직접 움직일 때", "Al mover una ventana directamente",
    ],
    "ワークスペースを追従させる": [
        "Move the workspace with it", "让工作区跟随移动", "작업 공간을 함께 이동", "Mover el espacio de trabajo con ella",
    ],
    "ペインに戻す": ["Return to pane", "返回窗格", "패널로 되돌리기", "Volver al panel"],
    "管理ウィンドウの位置を取得できませんでした。ペインに戻します。": [
        "Could not read the managed window's position. Returning it to its pane.",
        "无法读取受管理窗口的位置。将其返回窗格。",
        "관리 중인 창의 위치를 읽지 못했습니다. 패널로 되돌립니다.",
        "No se pudo leer la posición de la ventana administrada. Se devolverá a su panel.",
    ],
    "フルスクリーンのウィンドウもペインに戻す": [
        "Also return full-screen windows to their panes", "也将全屏窗口放回窗格",
        "전체 화면 창도 패널로 되돌리기", "Devolver también a su panel las ventanas a pantalla completa",
    ],
    "空になったワークスペースを自動的に削除する": [
        "Automatically delete workspaces when they become empty", "自动删除变为空的工作区",
        "비게 된 작업 공간 자동 삭제", "Eliminar automáticamente los espacios de trabajo cuando queden vacíos",
    ],
    "自動で追加したウィンドウのタブに切り替える": [
        "Switch to tabs of automatically added windows", "切换到自动添加的窗口的标签页",
        "자동으로 추가된 창의 탭으로 전환", "Cambiar a las pestañas de las ventanas añadidas automáticamente",
    ],
    "新しいワークスペースではタブバーを自動的に隠す": [
        "Automatically hide the tab bar in new workspaces", "在新工作区中自动隐藏标签栏",
        "새 작업 공간에서 탭 막대 자동으로 숨기기", "Ocultar automáticamente la barra de pestañas en espacios de trabajo nuevos",
    ],
    "メニューバーにカーソルを合わせると隠したタブバーを表示する": [
        "Show Hidden Tab Bar When Pointing at the Menu Bar", "指针移到菜单栏时显示隐藏的标签栏",
        "메뉴 막대를 가리키면 숨긴 탭 막대 표시", "Mostrar la barra de pestañas oculta al señalar la barra de menús",
    ],
    "WindowDock を終了": ["Quit WindowDock", "退出 WindowDock", "WindowDock 종료", "Salir de WindowDock"],
    "タブ": ["Tabs", "标签页", "탭", "Pestañas"],
    "「%@」のタブを復元": ["Restore Tabs in “%@”", "恢复“%@”的标签页", "‘%@’의 탭 복원", "Restaurar pestañas en «%@»"],
    "前回のタブに一致するウィンドウが選択されています。復元するウィンドウを確認してください。": [
        "Windows matching your previous tabs are checked. Choose which windows to restore.",
        "已勾选与上次标签页匹配的窗口。请选择要恢复的窗口。",
        "이전 탭과 일치하는 창이 선택되어 있습니다. 복원할 창을 선택하세요.",
        "Se han marcado las ventanas que coinciden con sus pestañas anteriores. Elija cuáles restaurar.",
    ],
    "%d件を復元": ["Restore %d", "恢复 %d 项", "%d개 복원", "Restaurar %d"],
    "表示": ["View", "视图", "보기", "Ver"],
    "ウィンドウを追加…": ["Add Window…", "添加窗口…", "창 추가…", "Añadir ventana…"],
    "選択中のタブを解除": ["Release Selected Tab", "解除所选标签页", "선택한 탭 해제", "Liberar pestaña seleccionada"],
    "タブバーを自動的に隠す": [
        "Automatically Hide Tab Bar", "自动隐藏标签栏", "탭 막대 자동으로 숨기기", "Ocultar automáticamente la barra de pestañas",
    ],
    "タブバーを隠すまでの秒数": [
        "Tab Bar Auto-Hide Delay (Seconds)", "标签栏自动隐藏延迟（秒）", "탭 막대를 숨기기까지의 시간(초)",
        "Tiempo antes de ocultar la barra de pestañas (segundos)",
    ],
    "空欄で保存すると、ポインタが離れてから%@秒、タブ切り替え後は%@秒で隠れます。": [
        "Leave blank to use the defaults: %@ seconds after the pointer leaves and %@ seconds after switching tabs.",
        "留空并保存以使用默认值：指针移开后 %@ 秒，切换标签页后 %@ 秒。",
        "비워 두고 저장하면 포인터가 떠난 후 %@초, 탭 전환 후 %@초 뒤에 숨깁니다.",
        "Deja el campo vacío para usar los valores predeterminados: %@ segundos al retirar el puntero y %@ al cambiar de pestaña.",
    ],
    "0以上の秒数を入力してください。": [
        "Enter a number of seconds greater than or equal to zero.", "请输入大于或等于零的秒数。",
        "0 이상의 초 단위 숫자를 입력하세요.", "Introduce un número de segundos mayor o igual que cero.",
    ],
    "タブバーの位置": ["Tab Bar Position", "标签栏位置", "탭 막대 위치", "Posición de la barra de pestañas"],
    "タブにアイコンだけを表示する（ウィンドウ名を隠す）": [
        "Show Only Icons in Tabs (Hide Window Names)", "标签页仅显示图标（隐藏窗口名称）",
        "탭에 아이콘만 표시(창 이름 숨기기)", "Mostrar solo iconos en las pestañas (ocultar nombres de ventana)",
    ],
    "タブにアイコンを表示しない（ウィンドウ名だけを表示する）": [
        "Hide Icons in Tabs (Show Only Window Names)", "标签页不显示图标（仅显示窗口名称）",
        "탭에 아이콘 숨기기(창 이름만 표시)", "Ocultar los iconos de las pestañas (mostrar solo nombres de ventana)",
    ],
    "同じアプリのタブをアイコン1つにまとめ、ホバーしてウィンドウを選ぶ": [
        "Group Tabs by App Icon; Hover to Choose a Window", "按应用图标合并标签页；悬停后选择窗口",
        "앱 아이콘 하나로 탭을 모으고 마우스를 올려 창 선택",
        "Agrupar pestañas por icono de app y elegir una ventana al pasar el cursor",
    ],
    "%@、%d個のウィンドウ": [
        "%@, %d windows", "%@，%d 个窗口", "%@: 창 %d개", "%@: %d ventanas",
    ],
    "まとめタブ、%d個": [
        "%d combined tabs", "%d 个组合标签页", "결합된 탭 %d개", "%d pestañas combinadas",
    ],
    "アイコンのクリックで開きます": [
        "Opens when you click the icon", "点击图标时打开", "아이콘을 클릭하면 열림", "Se abre al hacer clic en el icono",
    ],
    "タブのアイコンを薄くしてウィンドウ名と重ねる（名前を長く表示する）": [
        "Fade Tab Icons Behind Window Names (Show Longer Names)", "将标签页图标淡化并叠在窗口名称下（显示更长的名称）",
        "탭 아이콘을 흐리게 창 이름 뒤에 겹치기(이름을 더 길게 표시)",
        "Atenuar los iconos detrás de los nombres de ventana (mostrar nombres más largos)",
    ],
    "重ねたアイコンの不透明度": [
        "Faded Icon Opacity", "叠放图标的不透明度", "겹친 아이콘 불투명도", "Opacidad de los iconos atenuados",
    ],
    "タブバーをコンパクトにする": [
        "Compact Tab Bar", "紧凑标签栏", "탭 막대를 간결하게 표시", "Barra de pestañas compacta",
    ],
    "同じアプリのタブ名の共通部分を省略する": [
        "Shorten Common Prefixes in Tab Names from the Same App", "省略同一应用标签名称的共同前缀",
        "같은 앱의 탭 이름에서 공통 접두사 줄이기",
        "Acortar prefijos comunes en nombres de pestañas de la misma app",
    ],
    "「×」ボタンを選択中のタブにだけ表示する": [
        "Show × Only on the Selected Tab", "仅在选中的标签页上显示 × 按钮",
        "선택한 탭에만 × 버튼 표시", "Mostrar el botón × solo en la pestaña seleccionada",
    ],
    "同じアプリのタブを隣り合わせにする": [
        "Keep Tabs from the Same App Together", "让同一应用的标签页相邻",
        "같은 앱의 탭을 나란히 유지", "Mantener juntas las pestañas de la misma app",
    ],
    "アプリごとにタブの色を変える": [
        "Color Tabs by App", "按应用为标签页着色", "앱별로 탭 색상 구분", "Colorear las pestañas según la app",
    ],
    "選択中のタブにパンダを表示する": [
        "Show a Panda in the Selected Tab", "在选中的标签页中显示熊猫",
        "선택한 탭에 판다 표시", "Mostrar un panda en la pestaña seleccionada",
    ],
    "タブの色": ["Tab Colors", "标签页颜色", "탭 색상", "Colores de las pestañas"],
    "アプリのアイコンに近い色": [
        "Close to the App Icon", "接近应用图标的颜色", "앱 아이콘과 비슷한 색상", "Parecidos al icono de la app",
    ],
    "アプリごとに区別しやすい色": [
        "Easy to Tell Apart", "便于区分各应用的颜色", "앱끼리 구별하기 쉬운 색상", "Fáciles de distinguir entre apps",
    ],
    "タブバーの不透明度": [
        "Tab Bar Opacity", "标签栏不透明度", "탭 막대 불투명도", "Opacidad de la barra de pestañas",
    ],
    "不透明": ["Opaque", "不透明", "불투명", "Opaca"],
    "タブが収まらないときは2段にする": [
        "Wrap crowded tabs into two rows", "标签页放不下时分为两行", "탭이 모두 들어가지 않으면 두 줄로 표시",
        "Usar dos filas cuando no quepan las pestañas",
    ],
    "タブを解除": ["Release Tab", "解除标签页", "탭 해제", "Liberar pestaña"],
    "ウィンドウを閉じる": ["Close Window", "关闭窗口", "창 닫기", "Cerrar ventana"],
    "選択中のタブのウィンドウを閉じる": [
        "Close Selected Tab’s Window",
        "关闭所选标签页的窗口",
        "선택한 탭의 창 닫기",
        "Cerrar la ventana de la pestaña seleccionada"
    ],
    "他のタブのウィンドウをすべて閉じる": [
        "Close All Other Tabs’ Windows",
        "关闭其他所有标签页的窗口",
        "다른 모든 탭의 창 닫기",
        "Cerrar las ventanas de las demás pestañas"
    ],
    "右側のタブのウィンドウを閉じる": [
        "Close Windows of Tabs to the Right",
        "关闭右侧标签页的窗口",
        "오른쪽 탭의 창 닫기",
        "Cerrar las ventanas de las pestañas de la derecha"
    ],
    "左側のタブのウィンドウを閉じる": [
        "Close Windows of Tabs to the Left",
        "关闭左侧标签页的窗口",
        "왼쪽 탭의 창 닫기",
        "Cerrar las ventanas de las pestañas de la izquierda"
    ],
    "すべてのタブのウィンドウを閉じる": [
        "Close All Tabs’ Windows",
        "关闭所有标签页的窗口",
        "모든 탭의 창 닫기",
        "Cerrar las ventanas de todas las pestañas"
    ],
    "他のタブをすべて解除": ["Release All Other Tabs", "解除其他所有标签页", "다른 탭 모두 해제", "Liberar todas las demás pestañas"],
    "右側のタブを解除": ["Release Tabs to the Right", "解除右侧标签页", "오른쪽 탭 해제", "Liberar pestañas a la derecha"],
    "左側のタブを解除": ["Release Tabs to the Left", "解除左侧标签页", "왼쪽 탭 해제", "Liberar pestañas a la izquierda"],
    "すべてのタブを解除": ["Release All Tabs", "解除所有标签页", "모든 탭 해제", "Liberar todas las pestañas"],
    "次のタブ": ["Next Tab", "下一个标签页", "다음 탭", "Pestaña siguiente"],
    "前のタブ": ["Previous Tab", "上一个标签页", "이전 탭", "Pestaña anterior"],
    "直前に使ったタブ": ["Previously Used Tab", "上次使用的标签页", "직전에 사용한 탭", "Pestaña usada anteriormente"],
    "タブ%dを選択": ["Select Tab %d", "选择标签页 %d", "탭 %d 선택", "Seleccionar pestaña %d"],
    "前のペイン": ["Previous Pane", "上一个窗格", "이전 패널", "Panel anterior"],
    "次のペイン": ["Next Pane", "下一个窗格", "다음 패널", "Panel siguiente"],
    "ウィンドウを検索…": ["Find Window…", "搜索窗口…", "윈도우 검색…", "Buscar ventana…"],
    "ウィンドウを検索": ["Find Window", "搜索窗口", "윈도우 검색", "Buscar ventana"],
    "アプリ名、ウィンドウ名、ワークスペース名で検索": [
        "Search app, window, or workspace names", "搜索应用、窗口或工作区名称", "앱, 윈도우 또는 작업 공간 이름 검색",
        "Buscar nombres de apps, ventanas o espacios de trabajo"
    ],
    "登録済みのタブ": ["Registered Tab", "已注册标签页", "등록된 탭", "Pestaña registrada"],
    "未登録のウィンドウ": ["Unregistered Window", "未注册窗口", "등록되지 않은 윈도우", "Ventana sin registrar"],
    "未起動のアプリ": ["App Not Running", "未运行的应用", "실행 중이 아닌 앱", "App sin abrir"],
    "起動中のアプリ": ["Running App", "运行中的应用", "실행 중인 앱", "App en ejecución"],
    "%@ — 新規ウィンドウを開く": [
        "%@ — Open New Window", "%@ — 打开新窗口", "%@ — 새 윈도우 열기", "%@ — Abrir una ventana nueva",
    ],
    "ウィンドウとアプリを読み込み中…": [
        "Loading windows and apps…", "正在载入窗口和应用…", "윈도우 및 앱을 불러오는 중…", "Cargando ventanas y apps…",
    ],
    "ウィンドウ検索に未登録のウィンドウとアプリを含める": [
        "Include Unregistered Windows and Apps in Find Window", "在窗口搜索中包含未注册的窗口和应用",
        "윈도우 검색에 등록되지 않은 윈도우와 앱 포함", "Incluir ventanas sin registrar y apps en Buscar ventana",
    ],
    "一致する項目がありません。": ["No matches.", "没有匹配项。", "일치하는 항목이 없습니다.", "No hay coincidencias."],
    "切り替え": ["Switch", "切换", "전환", "Cambiar"],
    "タブにカーソルを合わせると切り替える": [
        "Switch Tabs on Hover", "悬停时切换标签页", "탭에 마우스를 올려 전환", "Cambiar pestañas al pasar el cursor"
    ],
    "最小化": ["Minimize", "最小化", "최소화", "Minimizar"],
    "拡大/縮小": ["Zoom", "缩放", "확대/축소", "Zoom"],
    "最大化 / 復元": ["Maximize / Restore", "最大化 / 还原", "최대화 / 복원", "Maximizar / Restaurar"],
    "列数を1 / 2に切替": ["Toggle Columns 1 / 2", "切换列数 1 / 2", "열 수 1 / 2 전환", "Alternar columnas 1 / 2"],
    "行数を1 / 2に切替": ["Toggle Rows 1 / 2", "切换行数 1 / 2", "행 수 1 / 2 전환", "Alternar filas 1 / 2"],
    "カスタム": ["Custom", "自定义", "사용자 지정", "Personalizado"],
    "ペイン": ["Pane", "窗格", "패널", "Panel"],
    "ペインを固定": ["Pin Pane", "固定窗格", "패널 고정", "Fijar panel"],
    "ペインの固定 / 解除": [
        "Pin / Unpin Pane", "固定 / 取消固定窗格", "패널 고정 / 해제", "Fijar / Desfijar panel",
    ],
    "タブの固定 / 解除": [
        "Pin / Unpin Tab", "固定 / 取消固定标签页", "탭 고정 / 해제", "Fijar / Desfijar pestaña",
    ],
    "固定中": ["Pinned", "已固定", "고정됨", "Fijado"],
    "音声を再生中": ["Playing audio", "正在播放音频", "오디오 재생 중", "Reproduciendo audio"],
    "別のデスクトップにあります": [
        "On another desktop", "位于其他桌面", "다른 데스크탑에 있음", "En otro escritorio",
    ],
    "ウィンドウのデスクトップの取得": [
        "getting the window's desktop", "获取窗口所在桌面", "창의 데스크탑 가져오기", "obtener el escritorio de la ventana",
    ],
    "ワークスペースをデスクトップに配置": [
        "placing the workspace on a desktop", "将工作区放到桌面", "작업 공간을 데스크탑에 배치",
        "colocar el espacio de trabajo en un escritorio",
    ],
    "ペイン %d": ["Pane %d", "窗格 %d", "패널 %d", "Panel %d"],
    "左右に分割": ["Split Left and Right", "左右分割", "좌우로 분할", "Dividir a izquierda y derecha"],
    "上下に分割": ["Split Top and Bottom", "上下分割", "상하로 분할", "Dividir arriba y abajo"],
    "現在のペインを左右に分割": [
        "Split Current Pane Left and Right", "左右分割当前窗格", "현재 패널을 좌우로 분할",
        "Dividir el panel actual a izquierda y derecha",
    ],
    "現在のペインを上下に分割": [
        "Split Current Pane Top and Bottom", "上下分割当前窗格", "현재 패널을 상하로 분할",
        "Dividir el panel actual arriba y abajo",
    ],
    "分割を解除": ["Remove All Splits", "取消所有分割", "모든 분할 해제", "Eliminar todas las divisiones"],
    "ペインを閉じる": ["Close Pane", "关闭窗格", "패널 닫기", "Cerrar panel"],
    "この分割を均等にする": [
        "Equalize This Split", "均分此分割", "이 분할 균등하게 만들기", "Igualar esta división",
    ],
    "左右の分割を均等にする": [
        "Equalize Left and Right Split", "均分左右分割", "좌우 분할 균등하게 만들기", "Igualar división izquierda y derecha",
    ],
    "上下の分割を均等にする": [
        "Equalize Top and Bottom Split", "均分上下分割", "상하 분할 균등하게 만들기", "Igualar división superior e inferior",
    ],
    "左右の比率": ["Left and Right Ratio", "左右比例", "좌우 비율", "Proporción izquierda y derecha"],
    "上下の比率": ["Top and Bottom Ratio", "上下比例", "상하 비율", "Proporción superior e inferior"],
    "比率を指定…": ["Other Ratio…", "指定比例…", "비율 지정…", "Otra proporción…"],
    "ペインの比率": ["Pane Ratio", "窗格比例", "패널 비율", "Proporción de los paneles"],
    "変更": ["Change", "更改", "변경", "Cambiar"],
    "この比率は使えません。": [
        "This ratio can’t be used.", "无法使用此比例。", "이 비율은 사용할 수 없습니다.", "No se puede usar esta proporción.",
    ],
    "%d個の数字を「:」で区切って入力してください（例: %@）。どのペインも全体の5%%以上にしてください。": [
        "Enter %d numbers separated by colons, such as %@. Give every pane at least 5%% of the total.",
        "请输入 %d 个用冒号分隔的数字，例如 %@。每个窗格至少占总体的 5%%。",
        "숫자 %d개를 콜론으로 구분해 입력하세요(예: %@). 모든 패널은 전체의 5%% 이상이어야 합니다.",
        "Escribe %d números separados por dos puntos, por ejemplo %@. Cada panel debe ocupar al menos el 5%% del total.",
    ],
    "右クリックで比率を変更": [
        "Right-click to change the ratio", "右键点击可更改比例", "오른쪽 클릭하여 비율 변경",
        "Haz clic derecho para cambiar la proporción",
    ],
    "この方向には分割されていません": [
        "Not Split in This Direction", "未在此方向分割", "이 방향으로 분할되지 않음", "Sin dividir en esta dirección",
    ],
    "ペインの境界をきりのよい比率に吸着させる": [
        "Snap Pane Dividers to Round Ratios", "将窗格分隔线吸附到整齐的比例", "패널 경계를 딱 맞는 비율에 맞추기",
        "Ajustar los divisores de paneles a proporciones exactas",
    ],
    "列を均等にする": ["Equalize Columns", "均分列", "열 균등하게 만들기", "Igualar columnas"],
    "行を均等にする": ["Equalize Rows", "均分行", "행 균등하게 만들기", "Igualar filas"],
    "表示中のペインを1つのタブにまとめる": [
        "Combine Shown Panes into One Tab", "将显示的窗格合并为一个标签页",
        "표시 중인 패널을 하나의 탭으로 합치기", "Combinar los paneles visibles en una pestaña",
    ],
    "タブのまとめを解除": ["Ungroup Tab", "取消合并标签页", "탭 묶음 해제", "Desagrupar pestaña"],
    "まとめたタブ": ["Combined Tab", "合并的标签页", "합친 탭", "Pestaña combinada"],
    "まとめたタブにあります": [
        "In a combined tab", "在合并的标签页中", "합친 탭에 있음", "En una pestaña combinada",
    ],
    "ペインの配置を変更できませんでした。": [
        "Could not change the pane layout.", "无法更改窗格布局。",
        "패널 배치를 변경하지 못했습니다.", "No se pudo cambiar la disposición de los paneles.",
    ],
    "%d行%d列 · ": ["Row %d, Col %d · ", "第%d行第%d列 · ", "%d행 %d열 · ", "Fila %d, col. %d · "],
    "システム設定 → プライバシーとセキュリティ → アクセシビリティで WindowDock を許可し、もう一度追加してください。": [
        "Allow WindowDock in System Settings → Privacy & Security → Accessibility, then add the window again.",
        "请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 WindowDock，然后重新添加。",
        "시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용에서 WindowDock을 허용한 후 다시 추가하세요.",
        "Permita WindowDock en Ajustes del Sistema → Privacidad y seguridad → Accesibilidad y vuelva a añadir la ventana.",
    ],
    "システム設定を開けませんでした。アクセシビリティ設定を手動で開いてください。": [
        "Could not open System Settings. Please open the Accessibility settings manually.",
        "无法打开系统设置。请手动打开辅助功能设置。",
        "시스템 설정을 열 수 없습니다. 손쉬운 사용 설정을 직접 여세요.",
        "No se pudieron abrir los Ajustes del Sistema. Abra los ajustes de Accesibilidad manualmente.",
    ],
    "キー・マウス監視を開始できませんでした。アクセシビリティ権限を確認し、WindowDock を起動し直してください。": [
        "Could not start key/mouse monitoring. Check the Accessibility permission and relaunch WindowDock.",
        "无法启动键盘/鼠标监控。请检查辅助功能权限并重新启动 WindowDock。",
        "키/마우스 감시를 시작할 수 없습니다. 손쉬운 사용 권한을 확인하고 WindowDock을 다시 실행하세요.",
        "No se pudo iniciar la supervisión de teclado/ratón. Compruebe el permiso de Accesibilidad y reinicie WindowDock.",
    ],
    "マウスジェスチャー": ["Mouse Gestures", "鼠标手势", "마우스 제스처", "Gestos del ratón"],
    "マウスジェスチャー…": ["Mouse Gestures…", "鼠标手势…", "마우스 제스처…", "Gestos del ratón…"],
    "マウスジェスチャーを使う": ["Use Mouse Gestures", "使用鼠标手势", "마우스 제스처 사용", "Usar gestos del ratón"],
    "ワークスペースの上で右ボタンを押したまま上下左右にドラッグし、ボタンを離すと割り当てた操作を実行します。修飾キーを押しながらの右ドラッグは、そのままアプリに届きます。": [
        "Hold the right button over a workspace, drag up, down, left, or right, and release to perform the assigned action. Right-drags with a modifier key held reach the app as usual.",
        "在工作区上按住右键向上、下、左、右拖动，松开按键即执行所分配的操作。按住修饰键进行的右键拖动会照常传给应用。",
        "작업 공간 위에서 오른쪽 버튼을 누른 채 상하좌우로 드래그하고 버튼을 놓으면 할당한 동작을 실행합니다. 수정 키를 누른 채 하는 오른쪽 드래그는 그대로 앱에 전달됩니다.",
        "Mantén pulsado el botón derecho sobre un espacio de trabajo, arrastra hacia arriba, abajo, la izquierda o la derecha y suéltalo para realizar la acción asignada. Arrastrar con el botón derecho mientras se mantiene una tecla modificadora llega a la app como siempre.",
    ],
    "このジェスチャーは「%@」に割り当て済みです。": [
        "This gesture is already assigned to “%@”.", "此手势已分配给“%@”。",
        "이 제스처는 이미 '%@'에 할당되어 있습니다.", "Este gesto ya está asignado a «%@».",
    ],
    "マウスジェスチャー設定を保存できませんでした: %@": [
        "Could not save mouse gestures: %@",
        "无法保存鼠标手势：%@",
        "마우스 제스처를 저장하지 못했습니다: %@",
        "No se pudieron guardar los gestos del ratón: %@",
    ],
    "マウスジェスチャーを開始できませんでした。アクセシビリティ権限を確認してください。": [
        "Could not start mouse gestures. Check the Accessibility permission.",
        "无法启动鼠标手势。请检查辅助功能权限。",
        "마우스 제스처를 시작할 수 없습니다. 손쉬운 사용 권한을 확인하세요.",
        "No se pudieron iniciar los gestos del ratón. Compruebe el permiso de Accesibilidad.",
    ],
    "追加にはアクセシビリティ権限が必要です。システム設定で現在の WindowDock を許可してください。": [
        "Accessibility permission is required to add windows. Allow the current WindowDock in System Settings.",
        "添加窗口需要辅助功能权限。请在系统设置中允许当前的 WindowDock。",
        "창을 추가하려면 손쉬운 사용 권한이 필요합니다. 시스템 설정에서 현재 WindowDock을 허용하세요.",
        "Se requiere permiso de Accesibilidad para añadir ventanas. Permita la WindowDock actual en Ajustes del Sistema.",
    ],
    "ウィンドウの位置・サイズが変わったため追加できませんでした。もう一度移動して離してください。": [
        "The window's position or size changed, so it could not be added. Drag it and release again.",
        "窗口的位置或大小已改变，无法添加。请重新拖动并松开。",
        "창의 위치나 크기가 바뀌어 추가할 수 없습니다. 다시 이동한 후 놓으세요.",
        "La posición o el tamaño de la ventana cambió y no se pudo añadir. Arrástrela y suéltela de nuevo.",
    ],
    "このウィンドウは既に登録されています。": [
        "This window is already registered.", "此窗口已注册。", "이 창은 이미 등록되어 있습니다.", "Esta ventana ya está registrada.",
    ],
    "一部のウィンドウを元に戻せませんでした": [
        "Some windows could not be restored", "部分窗口无法还原", "일부 창을 원래대로 되돌리지 못했습니다",
        "No se pudieron restaurar algunas ventanas",
    ],
    "終了": ["Quit", "退出", "종료", "Salir"],
    "戻って再試行": ["Go Back and Retry", "返回并重试", "돌아가서 다시 시도", "Volver y reintentar"],

    "ワークスペース": ["Workspaces", "工作区", "작업 공간", "Espacios de trabajo"],
    "ワークスペース %d": ["Workspace %d", "工作区 %d", "작업 공간 %d", "Espacio de trabajo %d"],
    "前回のワークスペースを復元": [
        "Restore Previous Workspaces", "恢复上次的工作区", "이전 작업 공간 복원", "Restaurar espacios de trabajo anteriores",
    ],
    "復元するワークスペースを選んでください。": [
        "Choose the workspaces to restore.", "请选择要恢复的工作区。", "복원할 작업 공간을 선택하세요.",
        "Elige los espacios de trabajo que restaurar.",
    ],
    "復元": ["Restore", "恢复", "복원", "Restaurar"],
    "復元しない": ["Don't Restore", "不恢复", "복원 안 함", "No restaurar"],
    "新規ワークスペース": ["New Workspace", "新建工作区", "새 작업 공간", "Nuevo espacio de trabajo"],
    "別のワークスペースへ移動": [
        "Move to Another Workspace", "移动到其他工作区", "다른 작업 공간으로 이동", "Mover a otro espacio de trabajo",
    ],
    "ワークスペース名を変更…": ["Rename Workspace…", "重命名工作区…", "작업 공간 이름 변경…", "Renombrar espacio de trabajo…"],
    "ワークスペース名を変更": ["Rename Workspace", "重命名工作区", "작업 공간 이름 변경", "Renombrar espacio de trabajo"],
    "ワークスペースを削除…": ["Delete Workspace…", "删除工作区…", "작업 공간 삭제…", "Eliminar espacio de trabajo…"],
    "次のワークスペース": ["Next Workspace", "下一个工作区", "다음 작업 공간", "Espacio de trabajo siguiente"],
    "前のワークスペース": ["Previous Workspace", "上一个工作区", "이전 작업 공간", "Espacio de trabajo anterior"],
    "全てのワークスペースを現在のワークスペースに統合": [
        "Merge All Workspaces into This One", "将所有工作区合并到当前工作区", "모든 작업 공간을 현재 작업 공간으로 병합",
        "Combinar todos los espacios de trabajo en el actual",
    ],
    "ワークスペース「%@」を削除しますか？": [
        "Delete workspace “%@”?", "要删除工作区“%@”吗？", "작업 공간 “%@”을(를) 삭제할까요?", "¿Eliminar el espacio de trabajo «%@»?",
    ],
    "閉じるだけでは前回の構成に残ります。削除すると次回の復元候補からも外れます。": [
        "Closing alone keeps it in the saved layout. Deleting also removes it from the restore candidates.",
        "仅关闭会保留在上次的配置中。删除后也会从下次的恢复候选中移除。", "닫기만 하면 이전 구성에 남습니다. 삭제하면 다음 복원 후보에서도 제외됩니다.",
        "Cerrar solo lo mantiene en la configuración guardada. Eliminar también lo quita de los candidatos de restauración.",
    ],
    "ワークスペースの操作": ["Workspace actions", "工作区操作", "작업 공간 작업", "Acciones del espacio de trabajo"],
    "閉じているワークスペース": ["Closed Workspaces", "已关闭的工作区", "닫힌 작업 공간", "Espacios de trabajo cerrados"],
    "開く": ["Open", "打开", "열기", "Abrir"],
    "同じ名前のワークスペースが既にあります。": [
        "A workspace with that name already exists.", "已存在同名工作区。", "같은 이름의 작업 공간이 이미 있습니다.",
        "Ya existe un espacio de trabajo con ese nombre.",
    ],
    "削除": ["Delete", "删除", "삭제", "Eliminar"],
    "ワークスペースを閉じる": ["Close Workspace", "关闭工作区", "작업 공간 닫기", "Cerrar espacio de trabajo"],
    "%d個のウィンドウ": ["%d windows", "%d 个窗口", "창 %d개", "%d ventanas"],
    "このウィンドウは別のワークスペースに登録されています。": [
        "This window is registered in another workspace.", "此窗口已注册到其他工作区。",
        "이 창은 다른 작업 공간에 등록되어 있습니다.", "Esta ventana está registrada en otro espacio de trabajo.",
    ],

    "追加": ["Add", "添加", "추가", "Añadir"],
    "タブに追加するウィンドウ": ["Windows to Add as Tabs", "要添加为标签页的窗口", "탭에 추가할 창", "Ventanas para añadir como pestañas"],
    "アプリ / ウィンドウ": ["App / Window", "应用 / 窗口", "앱 / 창", "App / Ventana"],
    "キャンセル": ["Cancel", "取消", "취소", "Cancelar"],
    "新しいタブ": ["New Tab", "新标签页", "새 탭", "Nueva pestaña"],
    "複数選択": ["Select Multiple", "多选", "여러 개 선택", "Seleccionar varias"],
    "追加できなくなったウィンドウ: %@": [
        "Window no longer available: %@", "窗口已不可添加：%@", "더 이상 추가할 수 없는 창: %@", "Ventana ya no disponible: %@",
    ],
    "開いているウィンドウ": ["Open Windows", "已打开的窗口", "열려 있는 창", "Ventanas abiertas"],
    "一覧を更新": ["Refresh Windows", "刷新窗口列表", "창 목록 새로 고침", "Actualizar ventanas"],
    "画面収録を許可してプレビューを表示…": [
        "Allow Screen Recording for Previews…", "允许录屏以显示预览…", "미리보기를 위해 화면 기록 허용…",
        "Permitir la grabación de pantalla para ver vistas previas…",
    ],
    "インストール済みのアプリ": [
        "Installed Apps", "已安装的应用", "설치된 앱", "Apps instaladas",
    ],
    "最近使った順に表示します。": [
        "Recently used apps appear first.",
        "最近使用的应用排在最前面。",
        "최근 사용한 앱부터 표시합니다.",
        "Las apps que has usado recientemente aparecen primero.",
    ],
    "アプリを選ぶと新しいウィンドウを開いて、このタブに追加します。起動していないアプリは起動し、起動中のアプリでは「新規ウィンドウ」を実行します。": [
        "Choose an app to open a new window in this tab. Apps that aren’t running are launched; running apps use their New Window command.",
        "选择应用后，会打开新窗口并添加到此标签页。未运行的应用会被启动；已运行的应用会执行“新建窗口”。",
        "앱을 선택하면 새 창을 열어 이 탭에 추가합니다. 실행 중이 아닌 앱은 실행하고, 실행 중인 앱은 '새 창' 명령을 사용합니다.",
        "Elige una app para abrir una ventana nueva en esta pestaña. Si no está abierta, se abre; si ya lo está, se usa su comando Nueva ventana.",
    ],
    "複数選択すると、まとめて開くか、新しいウィンドウを自動でこのワークスペースに追加するように設定できます。": [
        "Select several apps to open them together, or to add their new windows to this workspace automatically.",
        "选择多个应用后，可以一起打开，或设置为自动将其新窗口添加到此工作区。",
        "여러 앱을 선택하면 한꺼번에 열거나, 새 창을 이 작업 공간에 자동으로 추가하도록 설정할 수 있습니다.",
        "Selecciona varias apps para abrirlas juntas o para que sus ventanas nuevas se añadan automáticamente a este espacio de trabajo.",
    ],
    "右クリックすると Dock のようなメニューを表示します。": [
        "Right-click an app for a menu like its Dock menu.",
        "右键点按应用可显示类似程序坞的菜单。",
        "앱을 오른쪽 클릭하면 Dock과 비슷한 메뉴를 표시합니다.",
        "Haz clic con el botón derecho en una app para ver un menú como el del Dock.",
    ],
    "Finderに表示": ["Show in Finder", "在访达中显示", "Finder에서 보기", "Mostrar en Finder"],
    "新規ウィンドウ": ["New Window", "新建窗口", "새로운 윈도우", "Nueva ventana"],
    "非表示": ["Hide", "隐藏", "가리기", "Ocultar"],
    "非表示を解除": ["Show", "显示", "보기", "Mostrar"],
    "強制終了": ["Force Quit", "强制退出", "강제 종료", "Forzar salida"],
    "Dock のメニューを表示": ["Show Dock Menu", "显示程序坞菜单", "Dock 메뉴 보기", "Mostrar menú del Dock"],
    "Dock メニューの表示": [
        "showing the Dock menu", "显示程序坞菜单", "Dock 메뉴 표시", "mostrar el menú del Dock",
    ],
    "Dock メニューの「%@」の実行": [
        "choosing “%@” in the Dock menu", "执行程序坞菜单中的“%@”", "Dock 메뉴의 '%@' 실행",
        "elegir «%@» en el menú del Dock",
    ],
    "アプリを複数選択": [
        "Select Apps",
        "选择多个应用",
        "앱 여러 개 선택",
        "Seleccionar apps",
    ],
    "%d個のアプリで新しいウィンドウを開く": [
        "Open New Windows of %d Apps",
        "打开 %d 个应用的新窗口",
        "앱 %d개의 새 창 열기",
        "Abrir ventanas nuevas de %d apps",
    ],
    "%d個のアプリの新しいウィンドウを自動でこのワークスペースに追加": [
        "Automatically Add New Windows of %d Apps to This Workspace",
        "自动将 %d 个应用的新窗口添加到此工作区",
        "앱 %d개의 새 창을 이 작업 공간에 자동으로 추가",
        "Añadir automáticamente a este espacio de trabajo las ventanas nuevas de %d apps",
    ],
    "選んだアプリで今後開いたウィンドウを、自動的にこのワークスペースに追加します。アプリは起動しません。": [
        "Windows the chosen apps open from now on are added to this workspace automatically. The apps aren’t launched.",
        "所选应用此后打开的窗口会自动添加到此工作区。不会启动这些应用。",
        "선택한 앱에서 앞으로 여는 창을 이 작업 공간에 자동으로 추가합니다. 앱은 실행되지 않습니다.",
        "Las ventanas que abran las apps elegidas a partir de ahora se añadirán automáticamente a este espacio de trabajo. Las apps no se abren.",
    ],
    "新しいウィンドウを自動でこのワークスペースに追加します": [
        "New windows are added to this workspace automatically",
        "新窗口会自动添加到此工作区",
        "새 창을 이 작업 공간에 자동으로 추가합니다",
        "Las ventanas nuevas se añaden automáticamente a este espacio de trabajo",
    ],
    "%@は起動しましたが、追加できるウィンドウが見つかりませんでした。": [
        "%@ launched, but no window was available to add.",
        "%@ 已启动，但没有找到可添加的窗口。",
        "%@이(가) 실행되었지만 추가할 수 있는 창을 찾지 못했습니다.",
        "%@ se abrió, pero no se encontró ninguna ventana para añadir.",
    ],
    "起動できるアプリが見つかりませんでした。": [
        "No apps available to launch.", "找不到可启动的应用。", "실행할 수 있는 앱이 없습니다.", "No hay apps disponibles para abrir.",
    ],
    "このタブまたはウィンドウは利用できなくなりました。": [
        "This tab or window is no longer available.", "此标签页或窗口已不可用。", "이 탭 또는 창은 더 이상 사용할 수 없습니다.",
        "Esta pestaña o ventana ya no está disponible.",
    ],
    "追加できるウィンドウがありません。": [
        "No windows available to add.", "没有可添加的窗口。", "추가할 수 있는 창이 없습니다.", "No hay ventanas para añadir.",
    ],
    "新規ウィンドウの作成": ["opening a new window", "创建新窗口", "새 창 열기", "abrir una ventana nueva"],
    "ウィンドウ一覧の取得": ["listing windows", "获取窗口列表", "창 목록 가져오기", "obtener la lista de ventanas"],
    "「新規ウィンドウ」メニューの取得": [
        "finding an enabled New Window command", "查找可用的新建窗口命令", "사용 가능한 새 창 명령 찾기",
        "encontrar el comando Nueva ventana disponible",
    ],
    "%@を起動できませんでした: %@": [
        "Could not launch %@: %@", "无法启动 %@：%@", "%@을(를) 실행할 수 없습니다: %@", "No se pudo abrir %@: %@",
    ],
    "取得できなかったアプリ: %@": ["Apps that could not be read: %@", "无法读取的应用：%@", "가져오지 못한 앱: %@", "Apps no legibles: %@"],
    "、": [", ", "、", ", ", ", "],
    "追加できるウィンドウがありません。別のアプリで通常のウィンドウを開いてください。": [
        "No windows available to add. Open a regular window in another app.",
        "没有可添加的窗口。请在其他应用中打开普通窗口。",
        "추가할 수 있는 창이 없습니다. 다른 앱에서 일반 창을 여세요.",
        "No hay ventanas para añadir. Abra una ventana normal en otra app.",
    ],
    "ウィンドウを選んで追加。フルスクリーンは事前に解除してください。": [
        "Select windows to add. Exit full screen beforehand.",
        "选择要添加的窗口。请先退出全屏。",
        "추가할 창을 선택하세요. 전체 화면은 미리 해제하세요.",
        "Seleccione ventanas para añadir. Salga antes del modo de pantalla completa.",
    ],
    "Command + クリックで複数選択 / Shift + クリックで範囲選択": [
        "Command-click to select multiple / Shift-click to select a range",
        "Command + 点按多选 / Shift + 点按范围选择",
        "Command + 클릭으로 다중 선택 / Shift + 클릭으로 범위 선택",
        "Command + clic: selección múltiple / Shift + clic: rango",
    ],
    "選択したアプリの全ウィンドウを選択": [
        "Select All Windows of App", "选择该应用的所有窗口", "앱의 모든 창 선택", "Seleccionar todas las ventanas de la app",
    ],
    "%d件を追加": ["Add %d", "添加 %d 个", "%d개 추가", "Añadir %d"],

    "分割数は縦・横それぞれ1〜4にしてください。": [
        "Use 1–4 for both columns and rows.", "行数和列数都请设为 1–4。", "가로·세로 분할 수는 각각 1~4로 지정하세요.",
        "Use de 1 a 4 columnas y filas.",
    ],
    "分割表示の領域を取得できませんでした。": [
        "Could not get the split view area.", "无法获取分屏区域。", "분할 표시 영역을 가져올 수 없습니다.",
        "No se pudo obtener el área de la vista dividida.",
    ],
    "対象アプリ": ["the target app", "目标应用", "대상 앱", "la app de destino"],
    "%@（%@のウィンドウが収まりません）": [
        "%@ (%@’s window won’t fit)",
        "%@（%@ 的窗口无法放入）",
        "%@ (%@ 창이 맞지 않음)",
        "%@ (la ventana de %@ no cabe)",
    ],
    "%@の最小サイズにより、この方向には分割できません。": [
        "%@’s window won’t fit in this direction.",
        "%@ 的窗口无法放入此方向的窗格。",
        "%@ 창은 이 방향의 패널에 맞지 않습니다.",
        "La ventana de %@ no cabe en esta dirección.",
    ],
    "%@のサイズ・位置の制約により分割できないため、1×1表示に戻しました。": [
        "The panes could not fit %@’s window, so the workspace returned to 1×1.",
        "窗格无法容纳 %@ 的窗口，工作区已恢复为 1×1。",
        "패널에 %@ 창이 맞지 않아 작업 공간을 1×1로 되돌렸습니다.",
        "Los paneles no admiten la ventana de %@; el espacio de trabajo volvió a 1×1.",
    ],
    "%@のサイズ・位置の制約により、枠内に完全には収まりません。": [
        "%@’s window does not fully fit in the pane.",
        "%@ 的窗口无法完全放入窗格。",
        "%@ 창이 패널에 완전히 맞지 않습니다.",
        "La ventana de %@ no cabe por completo en el panel.",
    ],
    "⌃ Tab / ⌃ ⇧ Tab でタブを切替": [
        "⌃ Tab / ⌃ ⇧ Tab to switch tabs", "⌃ Tab / ⌃ ⇧ Tab 切换标签页",
        "⌃ Tab / ⌃ ⇧ Tab으로 탭 전환", "⌃ Tab / ⌃ ⇧ Tab para cambiar de pestaña",
    ],

    "ここに移動 / 入れ替え": ["Move / Swap Here", "移到此处 / 交换", "여기로 이동 / 교체", "Mover / intercambiar aquí"],
    "左": ["Left", "左", "왼쪽", "Izquierda"], "右": ["Right", "右", "오른쪽", "Derecha"],
    "上": ["Top", "上", "위", "Arriba"], "下": ["Bottom", "下", "아래", "Abajo"],
    "閉じる": ["Close", "关闭", "닫기", "Cerrar"],
    "ウィンドウを追加": ["Add Window", "添加窗口", "창 추가", "Añadir ventana"],
    "権限設定": ["Permission Settings", "权限设置", "권한 설정", "Ajustes de permisos"],
    "警告": ["Warning", "警告", "경고", "Advertencia"],
    "別のウィンドウをここへ移動して離す\nまたは、上の ＋ から追加\n\n異なるアプリをタブで切り替えられます。": [
        "Drag another window here and release,\nor add one with + above.\n\nSwitch between different apps with tabs.",
        "将其他窗口拖到此处松开，\n或通过上方的 + 添加。\n\n可用标签页在不同应用间切换。",
        "다른 창을 여기로 이동해 놓거나\n위의 +로 추가하세요.\n\n서로 다른 앱을 탭으로 전환할 수 있습니다.",
        "Arrastre otra ventana aquí y suéltela,\no añada una con + arriba.\n\nCambie entre apps distintas con pestañas.",
    ],
    "最大化 / 復元（空き領域のダブルクリックでも切替）": [
        "Maximize / Restore (also by double-clicking the empty area)", "最大化 / 还原（也可双击空白区域）",
        "최대화 / 복원(빈 영역을 더블 클릭해도 전환)", "Maximizar / Restaurar (también con doble clic en el área vacía)",
    ],
    "ドラッグして移動 / ダブルクリックで最大化": [
        "Drag to move / double-click to maximize", "拖动移动 / 双击最大化", "드래그하여 이동 / 더블 클릭으로 최대화",
        "Arrastre para mover / doble clic para maximizar",
    ],
    "横": ["Col ", "列 ", "열 ", "Col. "], "縦": ["Row ", "行 ", "행 ", "Fila "],
    "%@の分割数": ["%@ split count", "%@分屏数", "%@ 분할 수", "División de %@"],
    "追加にはアクセシビリティの許可が必要です": [
        "Accessibility permission is required to add", "添加需要辅助功能权限", "추가하려면 손쉬운 사용 허용이 필요합니다",
        "Se requiere permiso de Accesibilidad para añadir",
    ],
    "この帯へ移動して離すとタブに追加": [
        "Move onto this banner and release to add as a tab", "移到此横幅并松开即可添加为标签页",
        "이 띠로 이동해 놓으면 탭에 추가", "Mueva sobre este banner y suelte para añadir como pestaña",
    ],
    "配置を入れ替え": ["Swap Placement", "交换位置", "배치 교체", "Intercambiar posición"],
    "%d行 %d列": ["Row %d, Col %d", "第%d行 第%d列", "%d행 %d열", "Fila %d, col. %d"],
    "操作対象": ["Active", "当前操作", "조작 대상", "Activa"],
    "分割表示中": ["Shown in Split", "分屏显示中", "분할 표시 중", "Visible en división"],
    "未選択": ["Not Selected", "未选择", "선택 안 됨", "No seleccionada"],
    "元の位置に戻してタブから解除": [
        "Restore original position and release tab", "还原到原位置并解除标签页", "원래 위치로 되돌리고 탭에서 해제",
        "Restaurar posición original y liberar pestaña",
    ],
    "権限設定\n%@": ["Permission Settings\n%@", "权限设置\n%@", "권한 설정\n%@", "Ajustes de permisos\n%@"],

    // Automatic grouping
    "「%@」の新しいウィンドウを自動でこのワークスペースに追加": [
        "Automatically Add New “%@” Windows to This Workspace",
        "自动将“%@”的新窗口添加到此工作区",
        "‘%@’의 새 창을 이 작업 공간에 자동으로 추가",
        "Añadir automáticamente a este espacio de trabajo las ventanas nuevas de “%@”",
    ],
    "このアプリは識別できないため、新しいウィンドウを自動で追加できません。": [
        "This app can’t be identified, so its new windows can’t be added automatically.",
        "无法识别此应用，因此不能自动添加其新窗口。",
        "이 앱을 식별할 수 없어 새 창을 자동으로 추가할 수 없습니다.",
        "No se puede identificar esta app, así que sus ventanas nuevas no se pueden añadir automáticamente.",
    ],
    "%@ は識別できないため、新しいウィンドウを自動で追加できません。": [
        "%@ can’t be identified, so its new windows can’t be added automatically.",
        "无法识别 %@，因此不能自动添加其新窗口。",
        "%@을(를) 식별할 수 없어 새 창을 자동으로 추가할 수 없습니다.",
        "No se puede identificar %@, así que sus ventanas nuevas no se pueden añadir automáticamente.",
    ],
    "別のアプリを選ぶ…": ["Choose Another App…", "选择其他应用…", "다른 앱 선택…", "Elegir otra app…"],
    "新しいウィンドウを自動で追加するアプリを選ぶ…": [
        "Choose Apps Whose New Windows Are Added Automatically…",
        "选择自动添加其新窗口的应用…",
        "새 창을 자동으로 추가할 앱 선택…",
        "Elegir apps cuyas ventanas nuevas se añaden automáticamente…",
    ],
    "新しいウィンドウを自動で追加するアプリ…": [
        "Apps Whose New Windows Are Added Automatically…",
        "自动添加其新窗口的应用…",
        "새 창을 자동으로 추가하는 앱…",
        "Apps cuyas ventanas nuevas se añaden automáticamente…",
    ],
    "チェックしたアプリで今後開いたウィンドウを「%@」に追加します。チェックを外しても、追加済みのタブは残ります。": [
        "Windows the checked apps open from now on are added to “%@”. Unchecking an app keeps its existing tabs.",
        "勾选的应用此后打开的窗口会添加到“%@”。取消勾选后，已添加的标签页会保留。",
        "체크한 앱에서 앞으로 여는 창을 ‘%@’에 추가합니다. 체크를 해제해도 이미 추가된 탭은 남아 있습니다.",
        "Las ventanas que abran las apps marcadas a partir de ahora se añadirán a “%@”. Si desmarcas una app, sus pestañas se quedan.",
    ],
    "保存": ["Save", "保存", "저장", "Guardar"],
    "新しいウィンドウを自動で追加するアプリ": [
        "Apps Whose New Windows Are Added Automatically",
        "自动添加其新窗口的应用",
        "새 창을 자동으로 추가하는 앱",
        "Apps cuyas ventanas nuevas se añaden automáticamente",
    ],
    "これらのアプリで新しく開いたウィンドウは、自動的にこのワークスペースにタブとして追加されます。": [
        "New windows of these apps are added to this workspace as tabs automatically.",
        "这些应用新打开的窗口会自动作为标签页添加到此工作区。",
        "이 앱들에서 새로 연 창은 이 작업 공간에 탭으로 자동 추가됩니다.",
        "Las ventanas nuevas de estas apps se añaden automáticamente a este espacio de trabajo como pestañas.",
    ],
    "登録を解除": ["Remove", "移除", "등록 해제", "Quitar"],
    "登録": ["Add", "添加", "등록", "Añadir"],
    "その他のアプリを選ぶ…": ["Choose Other Apps…", "选择其他应用…", "다른 앱 선택…", "Elegir otras apps…"],
    "（「%@」に登録済み）": [
        " (new windows go to “%@”)",
        "（新窗口会添加到“%@”）",
        " (‘%@’에 등록됨)",
        " (sus ventanas nuevas van a “%@”)",
    ],
    "選んだアプリで今後開いたウィンドウを「%@」に追加します。アプリは起動しません。": [
        "Windows the chosen apps open from now on are added to “%@”. The apps aren’t launched.",
        "所选应用此后打开的窗口会添加到“%@”。不会启动这些应用。",
        "선택한 앱에서 앞으로 여는 창을 ‘%@’에 추가합니다. 앱은 실행되지 않습니다.",
        "Las ventanas que abran las apps elegidas a partir de ahora se añadirán a “%@”. Las apps no se abren.",
    ],
    "新しいウィンドウを自動で「%@」に追加しますか？": [
        "Automatically add new windows to “%@”?",
        "要自动将新窗口添加到“%@”吗？",
        "새 창을 ‘%@’에 자동으로 추가할까요?",
        "¿Añadir automáticamente las ventanas nuevas a “%@”?",
    ],
    "「%@」の追加先を「%@」から「%@」に変更します。": [
        "New windows of %1$@ will be added to “%3$@” instead of “%2$@”.",
        "“%1$@”的新窗口将添加到“%3$@”，而不是“%2$@”。",
        "‘%@’의 추가 대상을 ‘%@’에서 ‘%@’(으)로 변경합니다.",
        "Las ventanas nuevas de %1$@ se añadirán a “%3$@” en lugar de “%2$@”.",
    ],
    "追加済みのタブは移動しません。": [
        "Existing tabs stay where they are.", "已添加的标签页不会移动。", "이미 추가된 탭은 이동하지 않습니다.",
        "Las pestañas existentes no se mueven.",
    ],
    "%@で今後開いたウィンドウを追加します。": [
        "Windows that %@ opens from now on will be added.", "此后 %@ 打开的窗口会被添加。",
        "앞으로 %@에서 여는 창을 추가합니다.", "Se añadirán las ventanas que %@ abra a partir de ahora.",
    ],
    "今開いている%d件も追加": [
        "Also add the %d windows open now", "同时添加当前打开的 %d 个窗口", "지금 열려 있는 %d개도 추가",
        "Añadir también las %d ventanas abiertas ahora",
    ],
    "新しいウィンドウを自動で追加するにはアクセシビリティ権限が必要です。": [
        "Accessibility permission is required to add new windows automatically.",
        "自动添加新窗口需要辅助功能权限。",
        "새 창을 자동으로 추가하려면 손쉬운 사용 권한이 필요합니다.",
        "Se requiere permiso de Accesibilidad para añadir ventanas nuevas automáticamente.",
    ],
    "%@で新しく開いたウィンドウを、このワークスペースに追加します。": [
        "New windows of %@ will be added to this workspace.", "%@ 新打开的窗口会添加到此工作区。",
        "%@에서 새로 연 창을 이 작업 공간에 추가합니다.", "Las ventanas nuevas de %@ se añadirán a este espacio de trabajo.",
    ],
    "%@の自動追加を止めました。追加済みのタブは残ります。": [
        "New windows of %@ are no longer added automatically. Its tabs stay in the workspace.",
        "已停止自动添加 %@ 的新窗口。已添加的标签页会保留。",
        "%@의 자동 추가를 중지했습니다. 이미 추가된 탭은 남아 있습니다.",
        "Las ventanas nuevas de %@ ya no se añaden automáticamente. Sus pestañas se quedan en el espacio de trabajo.",
    ],
    "、新しいウィンドウを自動で追加するアプリ%d個": [
        ", %d apps whose new windows are added automatically",
        "，%d 个自动添加新窗口的应用",
        ", 새 창을 자동으로 추가하는 앱 %d개",
        ", %d apps cuyas ventanas nuevas se añaden automáticamente",
    ],
]
