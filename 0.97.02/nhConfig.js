let scritpsUrl = 'cli/0.97.02';

errorWindowButtons.push(['REPORT', `reportError({errID})`],['REMOVE USER+RESTART', `Slocal.set('User','');location.reload()`]);
basePage = ()=>{innerMain(pageMain(1));};
applyLanguage = (langStr)=>{
  return langStr
    .replace('+helperStrVer+', helperStrVer)
    .replace('+helperBuildNum+', helperBuildNum)
    .replace('+helperUrl+', helperUrl);
};
doLangSetup = (newData)=>{
  Slocal.set('Lang', newData);
  Slocal.set('LangVer', currentLangVer);
  mainLang = JSON.parse(applyLanguage(newData));
};
helperWindows = getElement('windowsXP');
helperHider = getElement('Professional');
windowButton = (text, func = '', style = '')=>{
  return `<button class=emptybtn style="padding:2px;color:var(--color-window);${style}" onclick="${func}">${text}</button>`;
};
let convertBytesToBigger = (bytes)=>{
  if (bytes < 1024)
    return bytes+' B';
  else if (bytes > 1024)
    return (bytes / 1024).toFixed(2)+ 'kB';
  else 
    return (bytes / 1048576).toFixed(2)+ 'mB';
};
helperRequest = (url, data, headers = '', fileUploadProgressElement = false)=>{
  return new Promise((resolve, reject)=>{
    if (url === false) {
      resolve(data);
      console.log(data);
    }
    let XHR = new XMLHttpRequest(),
        METHOD = 'GET';
    if (data !== false) {
      if (Slocal.get('User')) {
        METHOD = 'POST';
        if (data !== undefined) 
          if (typeof(data) !== 'object')
            data += `&token=${token}&device=${fp.staticName}`;
          else {
            data.append('token', token);
            data.append('device', fp.staticName);
          }
        else 
          data = `token=${token}&device=${fp.staticName}`;
      } else if (data !== undefined)
        METHOD = 'POST';
    }

    XHR.open(METHOD, url);

    if (typeof(data) !== 'object') {
      XHR.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
    }
    Consoles.log(headers);
    if (headers !== '')
      for (let header in headers) {
        XHR.setRequestHeader(header, headers[header]);
        Consoles.log(header, headers[header]);
      }

    if (fileUploadProgressElement != false)
      XHR.upload.onprogress = (e) => {
        if (e.lengthComputable) {
          let percentage = (e.loaded / e.total);
          fileUploadProgressElement.setAttribute('value', percentage);
        }
      };

    XHR.onreadystatechange = ()=>{
      if (XHR.readyState === 4 ) {
        if (XHR.status === 200) {
          console.info(convertBytesToBigger(XHR.response.length));
          servError = "\n\nADDR: "+url+"\n\nSERVER RESP:\n\n"+XHR.response;
          resolve(XHR.response);
        } else {
          servError = '';
          reject(new Error('Unknown error, code status '+XHR.status), XHR);
        }
      }
    };
    // .catch(e=>{console.error(e);getPromiseErrorPos(e)});;
    XHR.onerror = ()=>{
      servError = '';
      reject(new Error('Network error'), XHR);
    };

    if (data !== undefined) {
      XHR.send(data);
    } else {
      XHR.send();
    };
  });
};
linkActions = {
  '': ()=>                 {innerMain(pageMain())},
  find: ()=>               {pageFind()},
  list: ()=>               {pageFind(0)},
  shows: ()=>              {pageFind(1)},

  camp: (campId)=>         {getCamp(campId)},
  show: (showId)=>         {getShow(showId)},
  pere: (pereId)=>         {getPere(pereId)},
  news: ()=>               {globalNews()},
  newsC: (postId)=>        {getNewsWithComments(postId.split('|')[0], postId.split('|')[1], postId.split('|')[2])},
  vacs: ()=>               {globalVacs()},
  VacsC: (postId)=>        {getVacsWithComments(postId)},
  newsList: (gdpsId)=>     {helperNews(gdpsId.split('|')[0], gdpsId.split('|')[1])},
  special: ()=>            {innerMain(uvazuha())},
  about: ()=>              {innerMain(helperAbout())},

  drop: ()=>               {innerMain(dropWindow())},
  verify: ()=>             {innerMain(verifyWindow())},
  profile: ()=>            {innerMain(profilePage())},
  addedCamps: ()=>         {innerMain(profilePage(findsWindow(0)))},
  addedShows: ()=>         {innerMain(profilePage(findsWindow(1)))},
  addedPeres: ()=>         {innerMain(profilePage(findsWindow(2)))},
  addedWikis: ()=>         {innerMain(profilePage(wikisWindow()))},
  addCamp: ()=>            {innerMain(profilePage(addFind(0)))},
  editCamp: (campId)=>     {innerMain(profilePage(''));editFind(0, campId)},
  addShow: ()=>            {innerMain(profilePage(addFind(1)))},
  editShow: (showId)=>     {innerMain(profilePage(''));editFind(1, showId)},
  addPere: ()=>            {innerMain(profilePage(addFind(2)))},
  editPere: (pereId)=>     {innerMain(profilePage(''));editFind(2, pereId)},
  devices: ()=>            {innerMain(profilePage(''));profileDevices()},
  alarms: ()=>             {innerMain(profilePage(alarmsWindow()));GetAlarms()},
  profiles: (userId)=>     {otherProfile(userId,'pageFind(0)')},
  profCamps: (userId)=>    {otherProfile(userId,'pageFind(0)',otherCampsWindow)},
  profShows: (userId)=>    {otherProfile(userId,'pageFind(1)',otherShowsWindow)},
  profPeres: (userId)=>    {otherProfile(userId,'pageFind(2)',otherPeresWindow)},
  profWikis: (userId)=>    {otherProfile(userId,'pageFind(0)',otherWikisWindow)},
  color: ()=>              {innerMain(profilePage());clrEditPage()},
  binds: ()=>              {innerMain(profilePage());keyBindsCfg()},

  Wikis: ()=>              {pageWikiList()},
  wikis: ()=>              {pageWikiList()},
  wiki: (wikiId)=>         {pageGuides(wikiId)},
  wikiControl: (wikiId)=>  {innerMain(profilePage(''));wikiControl(wikiId)},
  wikiNew: ()=>            {createWiki(1)},
  wikiEdit: (wikiId)=>     {editWiki(wikiId,1)},
  wikiEditor: (wikiId)=>   {innerMain(profilePage(''));getGuidesAdmin(wikiId)},
  wikiFiles: (wikiId)=>    {innerMain(profilePage(''));wikiLoadFiles(wikiId)},
  wikiTemplates: (wikiId)=>{innerMain(profilePage(''));wikiLoadTemplates(wikiId)},
  wikiPage: (guidId)=>     {getGuide(guidId.split('.')[0],guidId.split('.')[1])},
  wikiPageNew: (wikiId)=>  {createGuide(wikiId,1)},
  wikiPageEdit: (guidId)=> {editGuide(guidId.split('.')[0],guidId.split('.')[1],1)},
  
  addVacs: (projId)=>      {innerMain(profilePage(addVacs(projId.split('|')[0],projId.split('|')[1])));},
  editVacs: (projId)=>     {innerMain(profilePage(''));editVacs(projId.split('|')[0],projId.split('|')[1],projId.split('|')[2])},
  vacans: (projId)=>       {innerMain(profilePage(''));getVacancies(projId.split('|')[0],projId.split('|')[1])},
  applies: (projId)=>      {innerMain(profilePage(''));vacResponses(projId.split('|')[0],projId.split('|')[1],projId.split('|')[2])},

  forum: (foruId)=>        {openForum(foruId)},
  forumPost: (forum)=>     {getForumPost(forum.split('.')[0],forum.split('.')[1])},

  gdpsLog: (gdpsId)=>      {innerMain(profilePage(''));getJoinLog(gdpsId)},
  campOwn: (campId)=>      {innerMain(profilePage(''));coownersMenu(campId,0)},
  showOwn: (showId)=>      {innerMain(profilePage(''));coownersMenu(showId,1)},
  pereOwn: (pereId)=>      {innerMain(profilePage(''));coownersMenu(pereId,2)},
  wikiOwn: (wikiId)=>      {innerMain(profilePage(''));coownersMenu(wikiId,-1)},
};
linkCommands = {
  switcher: (i)=> {switchScan(i)},
  en: ()=>        {replaceLang('EN',1)},
  ru: ()=>        {replaceLang('RU',1)},
  ua: ()=>        {replaceLang('UA',1)},
  jj: ()=>        {replaceLang('JJ',1)},
  dev: ()=>       {debugWindow()},
  deh: ()=>       {let i = debugWindow();hideWindow('DEVPANEL',i+'DEVPANEL');querySelect('[devpanel]').classList.replace('ANIM-create2','ANIM-hide2')},
  dropcolor: ()=> {innerMain(profilePage());clrEditPage();dropColorScheme();removeLink('dropcolor')},
  logAll: ()=>    {logAll = true},
};

if (location.search.includes('&test=')) {
	scritpsUrl = location.search.split('&test=')[1].split('&')[0] + '/'
}
loadVer = 3;
lazyScripts('./' + scritpsUrl + 'devpanel.js',[
  'debugWindow',
  'setupLangFromDevpanel'
]);
