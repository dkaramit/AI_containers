# .bashrc

parse_git_branch() {
     git branch 2> /dev/null | sed -e '/^[^*]/d' -e 's/* \(.*\)/\1/'
}

PROMPT_COMMAND=__prompt_command

__prompt_command() {
    PS1="\[\033[1;32m\]⟪\[\033 "

    local RCol='\[\e[0m\]'

    local Red='\[\e[0;31m\]'
    local Gre='\[\e[0;32m\]'

    #color text according exit code
    # local EXIT="$?"

    # if [ $EXIT != 0 ]; then
    #     PS1+="${Red}\u${RCol}"
    # else
    #     PS1+="${Gre}\u${RCol}"
    # fi

    # PS1+="\[\e[5;3;95m\]\u${RCol}"
    PS1+="\[\e[3;95m\]\u${RCol}"
    
    GIT=$(parse_git_branch)


    PS1+="\[\033[1;32m\]⟫\[\033[0;37m\]"


    PS1+="\[\033[1;32m\]⟬\[\033[0;36m\]\w\[\033[1;32m\]⟭\[\033[0;32m\]\[\033[0;38m\]"
    
    
    if [ "$GIT" != "" ]; then
    	PS1+="\[\033[1;32m\]\[\033[104;93m\]$(parse_git_branch)\[\033[1;32m\]${RCol}"
    	# PS1+="\[\033[1;32m\]⎨\[\033[104;90m\]$(parse_git_branch)\[\033[1;32m\]⎬${RCol}"
    fi 

    PS1+="\[\e[1;97m\]❯❯${RCol} "
}