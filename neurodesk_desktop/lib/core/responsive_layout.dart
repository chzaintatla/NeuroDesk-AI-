import 'dart:io'; 

class ResponsiveLayout { 
 // Screen width and height 
 final double screenWidth; 
 final double screenHeight; 
 final bool isWeb; 

 // Responsive dimensions 
 double topPadding; 
 double containerSize; 
 double fontLabel; 
 double fontButton; 
 double fontTitle; 
 double iconSize; 
 double buttonContainerWidth; 
 double bannerHeight; 
 double invoiceContainer; 
 double bannerWidth; 
 double appBarIconSize; 
 double appBarFontSize; 
 double appBarImageHeight; 
 double boxSizeHeight; 
 double boxSizeWidth; 
 double containerHeight; 
 double toolbarHeight; 
 double mainLogoWidth; 
 double mainLogoHeight; 
 double topBar; 
 double mainScreenButton; 
 double borderRadius; 
 double paddingMargin8; 
 double paddingMargin15; 
 double paddingMargin20; 
 double paddingMargin30; 
 double paddingMargin40; 
 double buttonWidth; 
 double columnSpacingList; 
 double columnSpacing; 
 double itemHeight; 
 double buttonStyle; 
 double fontSize20; 
 double addSubButtonWidth; 
 double addSubButtonHeight; 
 double guestureSize; 
 double textContainerWidth=70; 
 double textContainerHeight=50; 
 double extraIconSize=60; 
 double totalWidth=100; 
 double totalHeight=60; 
 double invoiceInputWidth=490; 
 double summeryWidth=200; 
 double scanBagFontSize; 
 double scanBagBannerSize=50; 
 double maxCharLength=141; 
 double baseFontSize=14; 
 double priceWidth=150; 
 double dropDownHeight=200; 
 double radioButtonsSize = 130; 
 double iconSize1 = 40; 
 double iconSize2 = 40; 
 double columnSpace = 15; 
 double runSpace = 10; 

 double topContainerWidth = 150; 
 double logoutIconSize = 30; 
 double topContainerPadding = 40; 
 double fontSizeButtons = 20; 
 double fontMainTitle = 14; 
 double fieldSize = 850; 
 double cleanTypeContainerSize = 250; 
 double containerWidth = 250; 
 double chargeCategoriesHeight=80; 
 var baseWidth=1366; 
 var baseHeight=1024; 

 ResponsiveLayout({ 
 required this.screenWidth, 
 required this.screenHeight, 
 this.isWeb = false, 
 }) : topPadding = 180, 
 containerSize = 700, 
 fontLabel = 20, 
 mainScreenButton=450, 
 fontButton = 20, 
 fontTitle = 50, 
 iconSize = 14, 
 buttonContainerWidth = 250, 
 bannerHeight = 70, 
 bannerWidth = 300, 
 appBarIconSize = 20, 
 topContainerWidth = 150, 
 appBarFontSize = 20, 
 boxSizeHeight=25, 
 boxSizeWidth=15, 
 invoiceContainer=70, 
 containerHeight=60, 
 toolbarHeight=100, 
 appBarImageHeight = 65, 
 mainLogoWidth = 100, 
 topBar=130, 
 borderRadius=20, 
 paddingMargin8=8, 
 paddingMargin15=15, 
 paddingMargin30=30, 
 paddingMargin20=20, 
 paddingMargin40=40, 
 buttonWidth=320, 
 columnSpacingList=25, 
 itemHeight=100, 
 buttonStyle=60, 
 fontSize20=20, 
 addSubButtonWidth=60, 
 addSubButtonHeight=55, 
 guestureSize=30, 
 textContainerWidth=70, 
 textContainerHeight=50, 
 extraIconSize=60, 
 scanBagFontSize=20, 
 baseFontSize=14, 
 columnSpacing=20, 
 priceWidth=150, 
 mainLogoHeight = 100{ 
 _calculateDimensions(); 
 } 

 void _calculateDimensions() { 
 // Web logic 
 if (isWeb) { 
 topPadding = 200; 
 if (screenWidth > 980) { 
 fontLabel = 16; 
 fontButton = 16; 
 fontTitle = 22; 
 iconSize= 25; 
 appBarIconSize = 30; 
 mainScreenButton=450; 
 containerSize = 700; 
 buttonContainerWidth = 200; 
 bannerWidth = 300; 
 mainLogoWidth = 400; 
 invoiceContainer=100; 
 boxSizeHeight=25; 
 boxSizeWidth=15; 
 topContainerWidth = 160; 
 topBar=150; 
 } else if (screenWidth > 585 && screenWidth <= 980) { 
 fontLabel = 16; 
 fontButton = 16; 
 fontTitle = 22; 
 appBarIconSize = 26; 
 containerSize = 500; 
 mainScreenButton=350; 
 buttonContainerWidth = 170; 
 bannerWidth = 250; 
 mainLogoWidth = 350; 
 topContainerWidth = 150; 
 } else { 
 fontLabel = 16; 
 fontButton = 14; 
 fontTitle = 20; 
 containerSize = 330; 
 mainScreenButton=250; 
 buttonContainerWidth = 150; 
 bannerWidth = 250; 
 mainLogoWidth = 350; 
 topContainerWidth = 150; 
 } 
 } else { 
 // Mobile and Tablet logic 
 if (Platform.isIOS || Platform.isAndroid) { 

 var widthRation=1.0; 

 var heightRatio=1.0; 

 if(baseWidth>screenWidth||baseHeight>screenHeight){ 
 widthRation=-((baseWidth-screenWidth)/baseWidth); 
 heightRatio=-((baseHeight-screenHeight)/baseHeight); 
 }else if(baseWidth<screenWidth||baseHeight<screenWidth){ 
 widthRation=((baseWidth-screenWidth)/baseWidth); 
 heightRatio=((baseHeight-screenHeight)/baseHeight); 
 }else{ 
 widthRation=0; 
 heightRatio=0; 
 } 

 var wFactor=((screenWidth+(screenWidth*widthRation))).abs(); 
 var hFactor=(screenHeight+(screenHeight*heightRatio)).abs(); 

 topPadding = (250/baseHeight*hFactor); 
 toolbarHeight=(100/baseHeight*hFactor); 
 containerSize = (900/baseWidth*wFactor); 
 mainScreenButton=(550/baseWidth*wFactor); 
 containerHeight= (80/baseHeight*hFactor); 
 topContainerWidth = (150/baseWidth*wFactor); 
 fontLabel = (22/baseWidth*wFactor); 
 fontButton = (30/baseWidth*wFactor); 
 fontTitle = (25/baseWidth*wFactor); 
 iconSize = (20/baseWidth*wFactor); 
 invoiceContainer = (80/baseHeight*hFactor); 
 appBarIconSize = (30/baseWidth*wFactor); 
 appBarFontSize = (23/baseWidth*wFactor); 
 buttonContainerWidth = (300/baseWidth*wFactor); 
 bannerHeight = (90/baseHeight*wFactor); 
 mainLogoHeight = (110/baseHeight*hFactor); 
 bannerWidth = (400/baseWidth*wFactor); 
 mainLogoWidth = (700/baseWidth*wFactor); 
 boxSizeHeight= (25/baseHeight*hFactor); 
 boxSizeWidth= (10/baseWidth*wFactor); 
 appBarImageHeight=(65/baseHeight*hFactor); 
 topBar=(140/baseWidth*wFactor); 
 borderRadius=(20/baseWidth*wFactor); 
 paddingMargin8=(8/baseWidth*wFactor); 
 paddingMargin15=(15/baseWidth*wFactor); 
 paddingMargin20=(20/baseWidth*wFactor); 
 paddingMargin30=(30/baseWidth*wFactor); 
 paddingMargin40=(30/baseWidth*wFactor); 
 buttonWidth=(320/baseWidth*wFactor); 
 columnSpacingList=(25/baseWidth*wFactor); 
 itemHeight=(100/baseHeight*hFactor); 
 buttonStyle=(60/baseHeight*hFactor); 
 fontSize20=(20/baseWidth*wFactor); 
 addSubButtonWidth=(60/baseWidth*wFactor); 
 addSubButtonHeight=(55/baseWidth*wFactor); 
 guestureSize=(30/baseWidth*wFactor); 
 textContainerWidth=(70/baseWidth*wFactor); 
 textContainerHeight=(70/baseWidth*wFactor); 
 extraIconSize=(60/baseWidth*hFactor); 
 totalWidth= (100/baseWidth*wFactor); 
 totalHeight= (110/baseWidth*wFactor); 
 invoiceInputWidth= (490/baseWidth*wFactor); 
 summeryWidth=(200/baseWidth*wFactor); 
 scanBagFontSize=(30/baseWidth*wFactor); 
 scanBagBannerSize=(70/baseWidth*wFactor); 
 maxCharLength=(141/baseWidth*wFactor); 
 baseFontSize=(14/baseWidth*wFactor); 
 columnSpacing=(20/baseWidth*wFactor); 
 priceWidth=(150/baseWidth*wFactor); 
 dropDownHeight=(200/baseHeight*hFactor); 
 iconSize1 = (40/baseHeight*hFactor); 
 iconSize2 = (50/baseHeight*hFactor); 
 radioButtonsSize = (130/baseWidth*wFactor); 
 topContainerPadding = (40/baseHeight*hFactor); 
 chargeCategoriesHeight = (80/baseHeight*hFactor); 
 } else { 
 // Desktop logic 
 if (screenWidth > 1440) { 
 topPadding = 250; 
 containerSize = 900; 
 mainScreenButton=500; 
 fontLabel = 30; 
 fontButton = 30; 
 fontTitle = 42; 
 iconSize = 20; 
 buttonContainerWidth = 300; 
 bannerHeight = 100; 
 mainLogoHeight = 120; 
 bannerWidth = 500; 
 invoiceContainer = 100; 
 mainLogoWidth = 600; 
 } else { 
 topPadding = 180; 
 containerSize = 700; 
 mainScreenButton=550; 
 fontLabel = 20; 
 fontButton = 20; 
 fontTitle = 34; 
 iconSize = 14; 
 buttonContainerWidth = 250; 
 bannerHeight = 70; 
 mainLogoHeight = 90; 
 bannerWidth = 300; 
 mainLogoWidth = 400; 
 } 
 } 
 } 
 } 
}
