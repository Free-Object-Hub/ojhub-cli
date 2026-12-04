debugWindow = ()=>{
  let devPanel = querySelect('[devpanel]');
  if (devPanel !== null) {
    subWindows.close(devPanel.id);
    removeLink('dev');
    return;
  }
  function checkbox(variable, code) {
    return `<input type=checkbox ${variable ? 'checked' : ''} onchange="${code}">`;
  }
  function option(value) {
    return `<option style=color:black value=${value}>${value}</option>`;
  }
  function radio(name, value) {
    return `<input type=radio name=${name} value=${value}>`;
  }
  function input(id) {
    return `<input style=color:black id=${id}>`;
  }
  function devBtn(text, func) {
    return `<button style=color:black onclick="${func}">${text}</button>`;
  }
  if (!location.search.includes('deh'))
    addLink('dev');
  subWindows.open('DEVPANEL',
    `<h2>newHelper.js ${newHelperVer} BUILD ${helperBuildNum} ver ${helperStrVer}</h2>`+
    `<p>COUNTRY: ${thisUser.cityData}</p>`+
    `<p>UPLOAD LANG PACKET</p>`+
    `<div style=background:black;text-align:left>`+
      `<input type=file id=FILELANG><br>`+
      devBtn('GOLANG', `setupLangFromDevpanel()`)+
    `</div>`+
    `<p>MAIN VARIABLES</p>`+
    `<div style=background:black;text-align:left>`+
      `ignoreCap ${checkbox(ignoreCap, 'ignoreCap=this.checked')}<br>`+
      `renderBeta ${checkbox(renderBeta, 'renderBeta=this.checked')}<br>`+
      `logAll ${checkbox(logAll, 'logAll=this.checked')}<br>`+
      // `API-ver <input value=${helperBuildNum} style=color:black onchange=formSdata(this.value)>`+
      `API-ver <select style=color:black onchange=formSdata(this.value)>`+
        option(117)+
        option(123)+
      `</select><br>`+
      devBtn('CLOSE ALL ERRORS', `querySelectAll('[iserror]').forEach(el=>{subWindows.close(el.id);});`)+'<br><br>'+
    `</div>`+
    `<p>OPEN CONTENT</p>`+
    `<div style=background:black;text-align:left>`+
      `getCamp ${radio('openFunc','getCamp')}<br>`+
      `getShow ${radio('openFunc','getShow')}<br>`+
      `pageGuides ${radio('openFunc','pageGuides')}<br>`+
      `otherProfile ${radio('openFunc','otherProfile')}<br>`+

      `ID ${input('openFuncID')}<br>`+
      devBtn('GO', "eval(`${querySelect('[name=openFunc]:checked').value}(${getElement('openFuncID').value})`)")+
    `</div>`,
  'devpanel style=width:500px;height:600px');
};
setupLangFromDevpanel = async ()=>{
  let file = getElement('FILELANG').files[0],
      text = await file.text();

  text = applyLanguage(text);

  Consoles.log(file.name);
  Consoles.log(text);
  mainLang = JSON.parse(text);
  getLink();
};